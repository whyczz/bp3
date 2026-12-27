(* Discovery is rooted at the caller, not BP3_ROOT or the live quest store. *)
open Syntax.Result_syntax
open Gitx
open Code_lookup

let run_git ~overrides ~unset_keys ~stderr_mode ~cap_mode ~timeout_s argv =
  run_argv_timeout ~overrides ~unset_keys ~stderr_mode ~cap_mode ~timeout_s argv

let git ~env ~run ~cwd ~path ?missing args =
  let overrides = ["GIT_NO_LAZY_FETCH","1"; "GIT_NO_REPLACE_OBJECTS","1";
                   "GIT_OPTIONAL_LOCKS","0"; "GIT_LITERAL_PATHSPECS","1";
                   "GIT_TRACE2","0"; "GIT_TRACE2_EVENT","0"; "GIT_TRACE2_PERF","0"] in
  (* Trace destinations can write even during rev-parse. Inherit no Git knobs. *)
  let unset_keys = Array.to_list env |> List.filter_map (fun pair ->
    if String.starts_with ~prefix:"GIT_" pair then
      Option.map (String.sub pair 0) (String.index_opt pair '=')
    else None) in
  match run ~overrides ~unset_keys ~stderr_mode:`Separate ~cap_mode:(`Abort (16 * 1024 * 1024))
          ~timeout_s:5. ("git" :: "--no-lazy-fetch" :: "-C" :: cwd :: args) with
  | `Ok (0, bytes, _) -> Ok bytes
  | `Ok (128, _, _) ->
      (match missing with
       | Some what -> cli_not_found what path
       | None -> invalid path ["unavailable Git object"])
  | `Timeout -> invalid path ["git timed out"]
  | `Overflow _ -> invalid path ["git output exceeded limit"]
  | `Ok _ | `Io_err _ | `Spawn_error _ | `Signaled _ | `Stopped _ ->
      invalid path ["incomplete Git read"]

let record path bytes =
  let n = String.length bytes in
  if n > 1 && bytes.[n-1] = '\n' then Ok (String.sub bytes 0 (n-1))
  else invalid path ["incomplete Git record"]

let object_id s =
  (String.length s = 40 || String.length s = 64) &&
  String.for_all (function '0'..'9' | 'a'..'f' -> true | _ -> false) s

let resolve ~env ~run ~cwd =
  let* root = git ~env ~run ~cwd ~path:cwd ~missing:"repository" ["rev-parse";"--show-toplevel"] in
  let* root = record cwd root in
  let* sha = git ~env ~run ~cwd:root ~path:"HEAD" ~missing:"commit"
      ["rev-parse";"--verify";"HEAD^{commit}"] in
  let* commit = record "HEAD" sha in
  if object_id commit then Ok (root, commit) else invalid "HEAD" ["invalid commit ID"]

(* -l supplies an independent length; require one complete -z record. *)
let tree_entry path raw =
  let bad () = invalid path ["expected a regular blob with known size"] in
  match String.split_on_char '\t' raw with
  | [header; name] when name = path ^ "\000" ->
      (match String.split_on_char ' ' header |> List.filter ((<>) "") with
       | [("100644" | "100755") as mode; "blob"; oid; size] when object_id oid ->
           (match int_of_string_opt size with
            | Some n when n >= 0 -> Ok (mode, oid, n)
            | _ -> bad ())
       | _ -> bad ())
  | _ -> bad ()

let read_blob ~env ~run ~root ~commit ?quest path =
  let read = git ~env ~run ~cwd:root ~path in
  let* entry = read ["ls-tree";"-z";"-l";commit;"--";path] in
  match entry, quest with
  | "", Some q -> cli_not_found "quest" q
  | _ ->
      let* mode, oid, size = tree_entry path entry in
      let* bytes = read ["cat-file";"blob";oid] in
      if String.length bytes <> size then invalid path ["incomplete blob"]
      else Ok {Blueprint.revision=commit; repo_path=path; mode; bytes}

let load ~env ~run ~cwd scope =
  let* root, commit = resolve ~env ~run ~cwd in
  let read = read_blob ~env ~run ~root ~commit in
  let* manifest = read Layout.manifest_file in
  let* context = read Layout.repo_context_file in
  let* host = parse_host ~commit ~manifest:manifest.bytes ~context:context.bytes in
  match scope with
  | Cli.All -> Ok host
  | Cli.Quest quest | Cli.Node (quest, _) ->
      let* () = Store.check_slug_r quest in
      let* book = read ~quest (Store.quest_json_path quest) in
      let* spec = parse_book host ~quest book.bytes in
      let* blob = match Quest_spec.quest_pin spec.chapters with
        | None -> Ok None
        | Some pin -> let+ blob = read (Layout.quest_dir quest ^ "/" ^ pin.path) in Some blob in
      attach host ~quest ~blob spec

let list_help =
  "bp3 code list [--quest Q [--node N]] [--kind coding|testing|profiling|reference]\n\
   List advisory summaries and required checks at HEAD. Example: bp3 code list --kind testing"

let show_help =
  "bp3 code show ID [--quest Q [--node N]]\n\
   Explain one practice, even outside scope. Example: bp3 code show cli-exits"

let discover ~cwd argv =
  let* query = Cli.parse_code argv in
  let* host = load ~env:(Unix.environment ()) ~run:run_git ~cwd query.scope in
  let* catalog = match Catalog.build Catalog.builtins with
    | Ok catalog -> Ok catalog
    | Error msg -> invalid "catalog" [msg] in
  answer ~catalog host query

let read_node ~cwd args =
  let* quest, node, commit = parse_read args in
  let git = git ~env:(Unix.environment ()) ~run:run_git ~cwd in
  Node_reading_io.read ~git ~record ~object_id ~cwd ~quest ~node ~commit

let run ~cwd argv =
  (match argv with
   | [h] when Cli.is_help h -> print_endline (list_help ^ "\n" ^ show_help ^ "\n" ^ read_help)
   | ["read";h] when Cli.is_help h -> print_endline read_help
   | "read" :: args -> read_node ~cwd args |> unwrap_cli_result |> Yojson.Safe.to_string |> print_endline
   | ["list";h] when Cli.is_help h -> print_endline list_help
   | ["show";h] when Cli.is_help h -> print_endline show_help
   | _ -> discover ~cwd argv |> unwrap_cli_result |> Yojson.Safe.to_string |> print_endline);
  0
