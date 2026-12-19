(* Discovery is rooted at the caller, not BP3_ROOT or the live quest store. *)
open Syntax.Result_syntax
open Gitx
open Code_lookup

let run_git ~overrides ~unset_keys ~stderr_mode ~cap_mode ~timeout_s argv =
  run_argv_timeout ~overrides ~unset_keys ~stderr_mode ~cap_mode ~timeout_s argv

let git ~run ~cwd ~path ?missing args =
  let overrides = ["GIT_NO_LAZY_FETCH","1"; "GIT_NO_REPLACE_OBJECTS","1";
                   "GIT_OPTIONAL_LOCKS","0"; "GIT_LITERAL_PATHSPECS","1"] in
  let unset_keys = ["GIT_DIR"; "GIT_COMMON_DIR"; "GIT_WORK_TREE"; "GIT_INDEX_FILE";
                    "GIT_OBJECT_DIRECTORY"; "GIT_ALTERNATE_OBJECT_DIRECTORIES";
                    "GIT_NAMESPACE"; "GIT_CEILING_DIRECTORIES"; "GIT_SHALLOW_FILE";
                    "GIT_CONFIG_COUNT"; "GIT_CONFIG_PARAMETERS"; "GIT_GLOB_PATHSPECS";
                    "GIT_NOGLOB_PATHSPECS"; "GIT_ICASE_PATHSPECS"] in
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

let resolve ~run ~cwd =
  let* root = git ~run ~cwd ~path:cwd ~missing:"repository" ["rev-parse";"--show-toplevel"] in
  let* root = record cwd root in
  let* sha = git ~run ~cwd:root ~path:"HEAD" ~missing:"commit"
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

let read_blob ~run ~root ~commit ?quest path =
  let read = git ~run ~cwd:root ~path in
  let* entry = read ["ls-tree";"-z";"-l";commit;"--";path] in
  match entry, quest with
  | "", Some q -> cli_not_found "quest" q
  | _ ->
      let* mode, oid, size = tree_entry path entry in
      let* bytes = read ["cat-file";"blob";oid] in
      if String.length bytes <> size then invalid path ["incomplete blob"]
      else Ok {Blueprint.revision=commit; repo_path=path; mode; bytes}

let load ~run ~cwd scope =
  let* root, commit = resolve ~run ~cwd in
  let read = read_blob ~run ~root ~commit in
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
