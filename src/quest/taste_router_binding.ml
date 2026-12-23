(* The owner pins a physical installation, independently of the checkout. *)
open Syntax.Result_syntax
open Taste_router_target

type identity = { device : int; inode : int; size : int; mtime : float; ctime : float }
type binding = { repo_id : int; canonical_root : string; executable : string; identity : identity }

let decode_identity =
  let open Json_decode in
  let number name = field name (int ~field:name) in
  let timestamp name = field name (function
    | `Float f when Float.is_finite f -> Ok f
    | `Int n -> Ok (float_of_int n)
    | _ -> Error [name]) in
  strict_object ~scope:"identity" ~allowed:["device";"inode";"size";"mtime";"ctime"]
    (let+ device = number "device" and+ inode = number "inode" and+ size = number "size"
     and+ mtime = timestamp "mtime" and+ ctime = timestamp "ctime" in
     {device; inode; size; mtime; ctime})

let decode =
  let open Json_decode in
  let path name = field name (string ~field:name)
    |> with_check (fun s -> not (Filename.is_relative s || String.contains s '\000'))
         (fun _ -> name) in
  let binding = strict_object ~scope:"binding"
      ~allowed:["repo_id";"canonical_root";"executable";"identity"]
      (let+ repo_id = field "repo_id" (int ~field:"repo_id")
       and+ canonical_root = path "canonical_root"
       and+ executable = path "executable"
       and+ identity = field "identity" decode_identity in
       {repo_id;canonical_root;executable;identity}) in
  strict_object ~scope:"" ~allowed:["version";"bindings"]
    (let+ _ = field "version" (int ~field:"version")
       |> with_check ((=) 1) (fun _ -> "unsupported version")
     and+ rows = field "bindings" (list_items ~field:"bindings" (fun _ -> binding)) in rows)
  |> fun doc ->
     let* rows = doc in
     fun _ -> check_unique ~kind:"repo_id" (fun b -> string_of_int b.repo_id) rows

let controlled kind path =
  let s = Unix.lstat path in
  s.st_kind = kind && s.st_uid = Unix.geteuid () && s.st_perm land 0o022 = 0

let outside repos path =
  List.for_all (fun (r : Repo_store.repo) ->
    let root = r.root_path in
    root <> "/" && path <> root && not (String.starts_with ~prefix:(root ^ "/") path)) repos

let read ~home repos =
  let config = Filename.concat (Unix.realpath home) ".config" in
  let dir = Filename.concat config "bp3" in
  let file = Filename.concat dir "taste-bindings.json" in
  if not (outside repos file && controlled Unix.S_DIR config &&
          controlled Unix.S_DIR dir && controlled Unix.S_REG file &&
          Unix.realpath file = file) then unbound ()
  else
    let raw = In_channel.with_open_bin file In_channel.input_all in
    match Taste_router_json.decode decode raw with Ok rows -> Ok rows | Error _ -> unbound ()

let installed repos b =
  let path = b.executable in
  let s = Unix.lstat path in
  let actual = {device=s.st_dev; inode=s.st_ino; size=s.st_size;
                mtime=s.st_mtime; ctime=s.st_ctime} in
  s.st_kind = Unix.S_REG && s.st_perm land 0o022 = 0 &&
  outside repos path && Unix.realpath path = path && actual = b.identity &&
  (Unix.access path [Unix.X_OK]; true)

let verify ~home repos {repo; _} =
  try
    match home with
    | Some dir when not (Filename.is_relative dir) ->
        let* bindings = read ~home:dir repos in
        (match List.find_opt (fun b -> b.repo_id = repo.repo_id) bindings with
         | Some b when b.canonical_root = repo.root_path &&
                       Unix.realpath repo.root_path = repo.root_path && installed repos b ->
             Ok b.executable
         | _ -> unbound ())
    | _ -> unbound ()
  with Unix.Unix_error _ | Sys_error _ | Invalid_argument _ | Stack_overflow -> unbound ()
