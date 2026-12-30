(* worktree — git worktree layers for bp3.
   Util layer: derive a central worktree path under
   $BP3_DESKS_DIR (/tmp/bp3-desks)/<repo>-<hash8>/{quests,runs,drafts,maps},
   create a worktree on a branch or detached at a commit,
   inspect its ref and dirty state, and remove it.
   The dirty refusal lives in the remove primitive itself,
   so no caller can forget it.
   Bookkeeping layer: machine-local SQLite `desks` table in bp3.sqlite
   (schema v3) keyed by (repo_id, run_id), with read+release fallback to
   legacy <main_root>/.bp3/desks/ and ~/.bp3/desks/<key>/.meta/, composed
   into prepare/check/exit/release/list [--all]. Dirty and stale stay
   derived, never stored. *)
open Gitx
open Syntax.Result_syntax

(* ---------- canonical repo & central desk paths ---------- *)
let canon p = try Unix.realpath p with Unix.Unix_error _ -> p

(* Canonicalize even when the leaf was just removed by walking up to
   the longest existing ancestor first. *)
let canon_best p =
  let rec go cur tail =
    try
      let real = Unix.realpath cur in
      List.fold_left Filename.concat real tail
    with Unix.Unix_error _ ->
      let parent = Filename.dirname cur in
      if parent = cur then p
      else go parent (Filename.basename cur :: tail) in
  go p []

let main_root () =
  match git_common_dir () with
  | Some common ->
      let c = canon common in
      if Filename.basename c = ".git" then canon (Filename.dirname c)
      else canon (current_root ())
  | None -> canon (current_root ())

let desks_base () =
  Layout.desks_base_of (Db.getenv_opt Layout.desks_env_var)

let current_repo_key () =
  let common = match git_common_dir () with
    | Some c -> canon c
    | None -> canon (current_root ()) in
  let mr = main_root () in
  Layout.repo_key (Filename.basename mr) common

let repo_desks_dir () =
  Layout.repo_desks_dir (desks_base ()) (current_repo_key ())

let repo_evidence_dir () =
  let base =
    Layout.evidence_base_of
      ~env_desks:(Db.getenv_opt Layout.desks_env_var)
      ~db_dir:(Filename.dirname (Db.resolve_path ())) in
  Layout.repo_desks_dir base (current_repo_key ())

let legacy_home_repo_desks_dir () =
  Layout.legacy_home_desks_dir (Db.getenv_opt "HOME") (current_repo_key ())

(* ---------- derivation ---------- *)
let has_dotdot s =
  let n = String.length s in
  let rec loop i = i + 1 < n && ((s.[i] = '.' && s.[i + 1] = '.') || loop (i + 1)) in
  loop 0

(* A run id names one path component under <repo_desks_dir>/runs/.
   It may carry timestamps and dots, but never a separator,
   never a leading dot or dash, and never "..": a derived
   path cannot escape the worktree root by construction. *)
let valid_run_id s =
  let n = String.length s in
  n >= 1 && s <> "." && s <> ".." && not (has_dotdot s) &&
  (let ok c =
     (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
     || (c >= '0' && c <= '9') || c = '-' || c = '_' || c = '.' in
   let rec loop i = i >= n || (ok s.[i] && loop (i + 1)) in
   s.[0] <> '.' && s.[0] <> '-' && loop 0)

let derive_path quest node run_id =
  let* () = Store.check_slug_r quest in
  let* () = Store.check_slug_r node in
  if not (valid_run_id run_id) then cli_usage ("invalid run id: " ^ run_id)
  else Ok (Layout.run_desk_dir (repo_desks_dir ()) quest node run_id)

(* ---------- git in a worktree ---------- *)
let abs_path p =
  if Filename.is_relative p then Filename.concat (main_root ()) p else p

let git_in dir args = run_capture ("git" :: "-C" :: dir :: args)
let git_in_ok dir args = run_status ("git" :: "-C" :: dir :: args) = 0

let common_dir_at root =
  let common,rc = git_in root ["rev-parse";"--path-format=absolute";"--git-common-dir"] in
  if rc=0 && common<>"" then Ok (canon common)
  else match Git_discover.discover root with
    | Some info when not (Sys.file_exists (Filename.concat info.common_dir "config")) ->
        Ok (canon info.common_dir)
    | _ -> cli_error Names.e_worktree (`Assoc []) "Cannot resolve repository for desk operations." 1

(* A reserved path and matching HEAD alone do not prove ownership. Git
   records the lock reason during add, before control returns to the caller. *)
let checkout_identity_with_marker ~marker ~common ~path ~owner =
  let registration,rc = git_in path ["rev-parse";"--absolute-git-dir";"--show-ref-format"] in
  let admin = match String.split_on_char '\n' registration with
    | [dir;"files"] -> dir
    | _ -> "" in
  let matches name expected =
    let file = Filename.concat admin name in
    (Unix.lstat file).st_kind=Unix.S_REG && String.trim (read_file_or file "")=expected in
  let inode p = let s = Unix.lstat p in s.st_dev,s.st_ino in
  try
    let dotgit = Filename.concat path ".git" in
    let registration = Unix.lstat dotgit in
    if rc=0 && admin<>"" && Unix.realpath path=path && registration.st_kind=Unix.S_REG &&
       Filename.dirname (Unix.realpath admin)=Filename.concat common "worktrees" &&
       matches "gitdir" dotgit && matches marker owner
    then Some (admin,inode admin,inode path,inode dotgit,inode (Filename.concat admin marker))
    else None
  with Unix.Unix_error _ | Sys_error _ -> None

let checkout_identity = checkout_identity_with_marker ~marker:"locked"

(* Git's worktree lock protects against pruning, not branch or index writes.
   Never reclaim an existing lock or unlink its replacement. *)
let with_checkout_lock admin name f =
  let path = Filename.concat admin name in
  let* fd =
    try Ok (Unix.openfile path [Unix.O_WRONLY;Unix.O_CREAT;Unix.O_EXCL;Unix.O_CLOEXEC] 0o600)
    with Unix.Unix_error _ -> cli_error Names.e_worktree (`Assoc ["path",json_str path])
      ("Review "^name^" is busy. Inspect the checkout before cleanup.") 1 in
  let release () =
    try
      let ours = Unix.fstat fd and live = Unix.lstat path in
      if ours.st_dev=live.st_dev && ours.st_ino=live.st_ino then Unix.unlink path
    with Unix.Unix_error (Unix.ENOENT,_,_) -> () in
  Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
    Fun.protect ~finally:release f)

let with_checkout_locks (admin,_,_,_,_) f =
  with_checkout_lock admin "HEAD.lock" (fun () ->
    with_checkout_lock admin "index.lock" f)

(* A process may keep its cwd or an open descriptor across a rename.
   Never ask Git to recursively unlink review files. Retain the snapshot
   alongside the coordinator's captures and leave the registration prunable.
   Compare across the scan and retirement to surface late writers. *)
let review_manifest ?registration ?(rel=".") path =
  let changed file = raise (Sys_error file) in
  let regular file s =
    (* A replaced FIFO must not block an open, nor may a symlink swap
       redirect the read to a different inode. *)
    let fd = Unix.openfile file [Unix.O_RDONLY;Unix.O_NONBLOCK;Unix.O_CLOEXEC] 0 in
    let ic = Unix.in_channel_of_descr fd in
    Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () ->
      let check () =
        let live = Unix.fstat fd in
        if live.Unix.st_kind<>Unix.S_REG || live.st_dev<>s.Unix.st_dev ||
           live.st_ino<>s.st_ino || live.st_size<>s.st_size ||
           live.st_mtime<>s.st_mtime || live.st_ctime<>s.st_ctime then changed file in
      check ();
      let digest = Digest.channel ic (-1) in
      check ();
      digest) in
  let rec walk rel file acc =
    let s = Unix.lstat file in
    let contents,acc = match s.st_kind with
      | Unix.S_REG -> regular file s,acc
      | Unix.S_LNK -> Unix.readlink file,acc
      | Unix.S_DIR ->
          "",Array.fold_left (fun all leaf ->
            walk (Filename.concat rel leaf) (Filename.concat file leaf) all)
            acc (Sys.readdir file)
      | _ -> changed file in
    let after = Unix.lstat file in
    if {after with st_atime=s.st_atime}<>s then changed file;
    (* Moving .git changes the root directory's size and timestamps.
       Compare its identity, permissions and full child set instead. *)
    let metadata = if rel="." then None else Some (s.st_size,s.st_mtime) in
    (rel,s.st_kind,s.st_dev,s.st_ino,s.st_perm,metadata,contents)::acc in
  try
    let entries = walk rel path [] in
    let entries = match registration with
      | None -> entries
      | Some file -> walk "./.git" file entries in
    Ok (List.sort compare entries)
  with Sys_error _ | Unix.Unix_error _ | End_of_file ->
    cli_error Names.e_worktree (`Assoc ["path",json_str path]) "Cannot inspect retained review files." 1

let retire_review ~root ~path ~dir ~identity ~check =
  let admin,admin_id,directory,pointer_id,lock_id = identity in
  let archive = Filename.concat dir "files" and registration = Filename.concat dir "registration" in
  let refuse () = cli_error Names.e_worktree (`Assoc ["path",json_str dir])
      ("Inspect retained review files at "^dir) 1 in
  let missing file =
    try ignore (Unix.lstat file); refuse ()
    with Unix.Unix_error (Unix.ENOENT,_,_) -> Ok ()
       | Unix.Unix_error _ -> refuse () in
  (* The original Git ownership lock fences moves and pruning from
     allocation through archival. Never unlock a public path to move it. *)
  let* manifest = review_manifest path in
  let* current = check () in
  if current<>identity then refuse () else
  let* observed = review_manifest path in
  if observed<>manifest then refuse () else
  let* () = missing registration in
  let* () = missing archive in
  let lock = Filename.concat admin "locked" in
  let inode file = let s = Unix.lstat file in s.st_dev,s.st_ino in
  let owned checkout =
    inode admin=admin_id && inode lock=lock_id && inode checkout=directory &&
    inode (Filename.concat checkout ".git")=pointer_id in
  (* Never rename a directory: an independent Git repository can register
     a worktree below any child even while the root's locks are held.
     Pin each parent as cwd. A regular destination also makes rename reject
     a directory swapped for a leaf after the inode comparison. *)
  let children dir = List.filter (fun (rel,_,_,_,_,_,_) ->
    rel<>"." && Filename.dirname rel=dir) manifest in
  let pointer_matches () =
    let pointer = List.filter (fun (rel,_,_,_,_,_,_) -> rel="./.git") manifest in
    review_manifest ~rel:"./.git" registration = Ok pointer in
  let restore name dest =
    (* Link never replaces a newer occupant. Keep the retained link
       for inspection even if the original path is now busy. *)
    Unix.link ~follow:false dest name;
    refuse () in
  let retain_leaf ?(validate=fun () -> true) name dest expected =
    Unix.close (Unix.openfile dest [Unix.O_CREAT;Unix.O_EXCL;Unix.O_WRONLY] 0o600);
    if not (validate ()) || inode name<>expected then refuse () else begin
      Unix.rename name dest;
      if inode dest=expected && (dest<>registration || pointer_matches ())
      then Ok () else restore name dest
    end in
  let rec retain (rel,kind,dev,ino,_,_,_) =
    let name = Filename.basename rel and dest = Filename.concat archive rel in
    let* () = if inode name=(dev,ino) then Ok () else refuse () in
    if kind<>Unix.S_DIR then retain_leaf name dest (dev,ino)
    else
      let* () = with_cwd_opt (Some name) (fun () ->
        let entries = children rel in
        let expected = List.map (fun (child,_,_,_,_,_,_) -> Filename.basename child) entries in
        if inode "."<>(dev,ino) || List.sort compare (Array.to_list (Sys.readdir "."))<>List.sort compare expected
        then refuse () else begin
          Unix.mkdir dest 0o700;
          List.fold_left (fun acc child -> let* () = acc in retain child) (Ok ()) entries
        end) in
      if inode name<>(dev,ino) then refuse () else (Unix.rmdir name; Ok ()) in
  let* () =
    try with_cwd_opt (Some path) (fun () ->
      if not (owned ".") || git_in path ["rev-parse";"--absolute-git-dir"]<>(admin,0)
      then refuse () else
      let* isolated = review_manifest "." in
      if isolated<>manifest || not (owned ".") || not (owned path) then refuse () else begin
        Unix.mkdir archive 0o700;
        let* () = children "." |> List.fold_left (fun acc ((rel,_,_,_,_,_,_) as child) ->
          let* () = acc in if rel="./.git" then Ok () else retain child) (Ok ()) in
        let pointer_only () = owned "." && owned path && Sys.readdir "."=[|".git"|] in
        let validate () =
          let expected = List.filter (fun (rel,_,_,_,_,_,_) -> rel="." || rel="./.git") manifest in
          review_manifest "." = Ok expected && pointer_only () in
        if not (pointer_only ()) || git_in "." ["rev-parse";"--absolute-git-dir"]<>(admin,0)
        then refuse () else retain_leaf ~validate ".git" registration pointer_id
      end)
    with Unix.Unix_error _ | Sys_error _ -> refuse () in
  let leaves = List.filter (fun (_,kind,_,_,_,_,_) -> kind<>Unix.S_DIR) in
  let verify () =
    let retained = review_manifest ~registration archive in
    try with_cwd_opt (Some path) (fun () ->
      if inode "."<>directory then refuse ()
      else if not (pointer_matches ()) then restore ".git" registration
      else if Sys.readdir "."=[||] && Result.map leaves retained=Ok (leaves manifest)
      then Ok () else refuse ())
    with Unix.Unix_error _ | Sys_error _ -> refuse () in
  let* () = verify () in
  let* () =
    try if inode lock<>lock_id then refuse () else (Unix.unlink lock; Ok ())
    with Unix.Unix_error _ -> refuse () in
  (* Removal by pathname can delete a replacement between the last
     observation and Git's lookup. Only inspect the retired registration;
     Git's normal maintenance owns reclamation of prunable metadata. *)
  let listing,rc = git_in root ["worktree";"list";"--porcelain";"-z"] in
  let rec prunable = function
    | [] | ""::_ -> false
    | field::rest -> String.starts_with ~prefix:"prunable" field || prunable rest in
  let rec retired = function
    | [] -> true
    | field::rest when field="worktree "^path -> prunable rest
    | _::rest -> retired rest in
  let* () = verify () in
  if rc=0 && retired (String.split_on_char '\000' listing) then
    (try Unix.rmdir path; missing path with Unix.Unix_error _ -> refuse ())
  else refuse ()

(* All (canonical worktree path, short branch name option) pairs from main_root. *)
let worktree_branch_pairs () =
  let out, code = git_in (main_root ()) ["worktree"; "list"; "--porcelain"] in
  if code <> 0 || out = "" then []
  else
    let lines = String.split_on_char '\n' out in
    let rec go cur_wt cur_br acc = function
      | [] ->
          (match cur_wt with Some p -> List.rev ((canon_best p, cur_br) :: acc) | None -> List.rev acc)
      | ln :: rest ->
          let t = String.trim ln in
          if t = "" then
            let acc = match cur_wt with Some p -> (canon_best p, cur_br) :: acc | None -> acc in
            go None None acc rest
          else match Util.strip_prefix ~prefix:"worktree " t with
          | Some p -> go (Some p) cur_br acc rest
          | None ->
              (match Util.strip_prefix ~prefix:"branch " t with
               | Some r ->
                   let b = match Util.strip_prefix ~prefix:"refs/heads/" r with Some s -> s | None -> r in
                   go cur_wt (Some b) acc rest
               | None -> go cur_wt cur_br acc rest) in
    go None None [] lines

(* Branches checked out in any worktree, the main one included. *)
let checked_out_branches () =
  List.filter_map snd (worktree_branch_pairs ())

type prune_warning = {
  pw_code : string;
  pw_exit_code : int;
  pw_stale_desks : string list;
  pw_detail : string;
  pw_message : string;
}

let stale_worktree_paths pairs =
  List.filter_map (fun (p, _) -> if not (Sys.file_exists p) then Some p else None) pairs

let classify_prune_result ~code ~output ~stale_desks =
  let detail = String.trim output in
  if code = 0 && stale_desks = [] then None
  else
    let n = List.length stale_desks in
    let message =
      if n > 0 then
        Printf.sprintf
          "git worktree prune failed or left %d stale desk entry(ies) (exit %d); retry outside sandbox or run git worktree prune manually."
          n code
      else
        Printf.sprintf
          "git worktree prune failed (exit %d); retry outside sandbox or run git worktree prune manually."
          code in
    Some {
      pw_code = Names.w_worktree_prune_failed;
      pw_exit_code = code;
      pw_stale_desks = stale_desks;
      pw_detail = detail;
      pw_message = message;
    }

let prune_warning_to_json w =
  `Assoc [
    ("code", json_str w.pw_code);
    ("exit_code", `Int w.pw_exit_code);
    ("stale_desks", `List (List.map json_str w.pw_stale_desks));
    ("detail", json_str w.pw_detail);
    ("message", json_str w.pw_message);
  ]

let prune_git_worktrees ~mr =
  let output, code =
    run_capture ~merge_stderr:true ("git" :: "-C" :: mr :: [ "worktree"; "prune" ]) in
  let stale_desks = stale_worktree_paths (worktree_branch_pairs ()) in
  classify_prune_result ~code ~output ~stale_desks

let prune_stale_worktrees_if_needed () =
  if stale_worktree_paths (worktree_branch_pairs ()) <> [] then
    ignore (prune_git_worktrees ~mr:(main_root ()))

let worktrees_holding_branch branch =
  List.filter_map (fun (p, br) -> if br = Some branch then Some p else None)
    (worktree_branch_pairs ())

(* ---------- inspect ---------- *)
type inspection = {
  ipath : string; iref : string; idetached : bool;
  idirty : bool; ichanged : int;
}

let inspect_info path : (inspection, cli_err) result =
  let abs = abs_path path in
  let* () = if Sys.file_exists abs then Ok () else cli_not_found "worktree" path in
  let* info =
    match Git_discover.discover abs with
    | Some i -> Ok i
    | None ->
        cli_error Names.e_not_found (`Assoc [("worktree", json_str path)])
          "Path is not a git worktree." 2 in
  let* () =
    if info.Git_discover.toplevel = canon abs then Ok ()
    else cli_error Names.e_not_found (`Assoc [("worktree", json_str path)])
           "Path is not a worktree root." 2 in
  let* (ref_, detached) =
    match Git_discover.read_head info with
    | Some (Git_discover.Branch (br, _)) -> Ok (br, false)
    | Some (Git_discover.Detached sha) -> Ok (sha, true)
    | None ->
        cli_error Names.e_not_found (`Assoc [("worktree", json_str path)])
          "Worktree has no readable HEAD." 2 in
  let status, _ = git_in abs ["status"; "--porcelain"] in
  let lines = List.filter (fun l -> String.trim l <> "")
    (String.split_on_char '\n' status) in
  Ok { ipath = path; iref = ref_; idetached = detached;
       idirty = lines <> []; ichanged = List.length lines }

let inspect_json i =
  `Assoc [("ok", `Bool true); ("path", json_str i.ipath);
          ("ref", json_str i.iref); ("detached", `Bool i.idetached);
          ("dirty", `Bool i.idirty); ("changed_count", `Int i.ichanged)]

(* ---------- create ---------- *)
let valid_branch b =
  let n = String.length b in
  n >= 1 && b.[0] <> '-' && not (has_dotdot b) &&
  (let rec loop i =
     i >= n || (let c = b.[i] in c <> ' ' && c <> '\t' && c <> '\n' && loop (i + 1)) in
   loop 0)

let do_create ?base path branch commit : (Yojson.Safe.t, cli_err) result =
  let* () =
    match branch, commit with
    | Some _, Some _ | None, None ->
        cli_usage "worktree create needs exactly one of --branch or --commit"
    | _ -> Ok () in
  let abs = abs_path path in
  let* () =
    if Sys.file_exists abs then
      cli_error Names.e_exists (`Assoc [("path", json_str path)])
        "Worktree path already exists." 1
    else Ok () in
  let* resolved_base =
    match base with
    | None -> Ok None
    | Some b ->
        (match resolve_commit b with
         | Some full -> Ok (Some full)
         | None -> cli_not_found "base ref" b) in
  let* args =
    match branch, commit with
    | Some b, None ->
        let* () = if valid_branch b then Ok () else cli_usage ("invalid branch: " ^ b) in
        prune_stale_worktrees_if_needed ();
        let* () =
          if List.mem b (checked_out_branches ()) then
            cli_error Names.e_branch_checked_out (`Assoc [("branch", json_str b)])
              "Branch is already checked out in another worktree." 1
          else Ok () in
        Ok (match ref_tip ("refs/heads/" ^ b) with
            | Some _ -> ["worktree"; "add"; abs; b]
            | None ->
                (match resolved_base with
                 | Some base_sha -> ["worktree"; "add"; "-b"; b; abs; base_sha]
                 | None -> ["worktree"; "add"; "-b"; b; abs]))
    | None, Some c ->
        let+ full = match resolve_commit c with Some f -> Ok f | None -> cli_not_found "commit" c in
        ["worktree"; "add"; "--detach"; abs; full]
    | _ -> cli_usage "worktree create needs exactly one of --branch or --commit" in
  Util.mkdir_p (Filename.dirname abs);
  let rec try_add attempts_left =
    if run_status (git args) = 0 then Ok ()
    else
      match branch with
      | Some b when List.mem b (checked_out_branches ()) ->
          cli_error Names.e_branch_checked_out (`Assoc [("branch", json_str b)])
            "Branch is already checked out in another worktree." 1
      | _ when attempts_left > 1 ->
          Unix.sleepf 0.05;
          try_add (attempts_left - 1)
      | _ ->
          cli_error Names.e_worktree (`Assoc [("path", json_str path)])
            "git worktree add failed; check the path and ref and retry." 1 in
  let* () = try_add 3 in
  let+ i = inspect_info path in
  inspect_json i

(* Bounded upward rmdir from a removed desk path, stopping at stop_at
   (never removing stop_at itself or anything outside stop_at/). *)
let prune_empty_parents ~stop_at path =
  let stop = canon_best stop_at in
  let target = canon_best (abs_path path) in
  let rec go acc = function
    | [] -> List.rev acc
    | cur :: rest ->
        (match Unix.rmdir cur with
         | () -> go (cur :: acc) rest
         | exception Unix.Unix_error _ -> List.rev acc) in
  go [] (Layout.empty_parent_candidates ~stop_at:stop target)

let prune_desk_empty_parents path =
  let c_abs = canon_best (abs_path path) in
  let stops =
    [ Some (canon_best (repo_desks_dir ()));
      Option.map canon_best (legacy_home_repo_desks_dir ());
      Some (Filename.concat (main_root ()) Layout.legacy_desks_root) ]
    |> List.filter_map Fun.id in
  match List.find_opt (fun stop -> String.starts_with ~prefix:(stop ^ "/") c_abs) stops with
  | Some stop -> prune_empty_parents ~stop_at:stop path
  | None -> []

(* ---------- remove: the dirty refusal lives here ---------- *)
let do_remove path force : (Yojson.Safe.t, cli_err) result =
  let* info = inspect_info path in
  let* () =
    if info.idirty && not force then
      cli_error Names.e_dirty_tree
        (`Assoc [("path", json_str path); ("changed_count", `Int info.ichanged)])
        "Worktree is dirty; commit the work or remove with --force." 1
    else Ok () in
  let abs = abs_path path in
  let mr = main_root () in
  let* () =
    if mr <> "" && mr = canon abs then
      cli_error Names.e_main_worktree (`Assoc [("path", json_str path)])
        "Refusing to remove the main worktree." 1
    else Ok () in
  let args = ["worktree"; "remove"] @ (if force then ["--force"] else []) @ [abs] in
  let* () =
    if run_status ("git" :: "-C" :: mr :: args) = 0 then Ok ()
    else if not (Sys.file_exists abs) then
      cli_error Names.e_worktree (`Assoc [("path", json_str path)])
        "git worktree remove failed (directory removed but git worktree metadata remained); retry or run bp3 harness desk prune." 1
    else
      let* again = inspect_info path in
      if again.idirty && not force then
        cli_error Names.e_dirty_tree
          (`Assoc [("path", json_str path); ("changed_count", `Int again.ichanged)])
          "Worktree is dirty; commit the work or remove with --force." 1
      else
        cli_error Names.e_worktree (`Assoc [("path", json_str path)])
          "git worktree remove failed; inspect the worktree and retry." 1 in
  ignore (prune_desk_empty_parents path);
  Ok (`Assoc [("ok", `Bool true); ("path", json_str path); ("removed", `Bool true)])

(* ---------- bookkeeping: SQLite desks table (schema v3) ---------- *)
(* One row per Run in bp3.sqlite `desks(repo_id, run_id, ...)` written inside
   BEGIN IMMEDIATE with INSERT OR IGNORE so parallel writers for distinct
   Run IDs never clobber each other. Dirty and stale are never stored; they
   are recomputed live by check/list from git. Release deletes the SQLite row.
   Zero <repo_desks_dir>/.meta/*.json files are written.
   Legacy <main_root>/.bp3/desks/*.json and ~/.bp3/desks/<key>/.meta/*.json
   records remain read-only fallback on load and unlinked on release. *)
type record = {
  r_run : string; r_quest : string; r_node : string;
  r_path : string; r_ref : string; r_detached : bool;
  r_created : int;
}

let desks_meta_dir () = Layout.desks_meta_dir (repo_desks_dir ())
let legacy_home_desks_dir () =
  match legacy_home_repo_desks_dir () with
  | Some d ->
      let meta = Layout.desks_meta_dir d in
      if canon_best meta = canon_best (desks_meta_dir ()) then None else Some meta
  | None -> None
let legacy_desks_dir () = Filename.concat (main_root ()) Layout.legacy_desks_meta_dir

let legacy_meta_dirs () =
  (match legacy_home_desks_dir () with Some d -> [ d ] | None -> [])
  @ [ legacy_desks_dir () ]

let kind_of_record r =
  match r.r_node with
  | "(quest)" -> "quest"
  | "(map)" -> "map"
  | "(draft)" -> "draft"
  | _ -> "run"

let record_of_sql ?(offset = 0) (row : Sqlite3.Data.t array) =
  {
    r_run = Db.data_to_str row.(offset + 0);
    r_quest = Option.value (Db.data_to_str_opt row.(offset + 1)) ~default:"";
    r_node = Option.value (Db.data_to_str_opt row.(offset + 2)) ~default:"";
    r_path = Db.data_to_str row.(offset + 3);
    r_ref = Db.data_to_str row.(offset + 4);
    r_detached = Db.data_to_int row.(offset + 5) <> 0;
    r_created = Db.data_to_int row.(offset + 6);
  }

let with_desks_read ~default f =
  let db_path = Db.resolve_path () in
  if db_path <> ":memory:" && not (Sys.file_exists db_path) then default
  else
    try
      let repo_root = Repo_store.resolve_main_root (main_root ()) in
      Db.with_db ~path:db_path (fun db ->
          match Repo_store.resolve_repo_id_for_read_in db repo_root with
          | None -> default
          | Some repo_id -> f db repo_id)
    with Db.Error _ | Sqlite3.Error _ | Sys_error _ -> default

let record_of_json j =
  match Util.get_str_opt j "run_id" with
  | None -> None
  | Some run ->
      Some { r_run = run;
             r_quest = Util.get_str j "quest" (Util.get_str j "graph" "");
             r_node = Util.get_str j "node" "";
             r_path = Util.get_str j "path" "";
             r_ref = Util.get_str j "ref" "";
             r_detached = Util.get_bool j "detached" false;
             r_created = Util.get_int j "created_ts" 0 }

let load_record_file file =
  if not (Sys.file_exists file) then None
  else
    try record_of_json (Yojson.Safe.from_string (read_file_or file ""))
    with Sys_error _ | Yojson.Json_error _ | Yojson.Safe.Util.Type_error _ -> None

let load_record_in db ~repo_id run_id =
  match
    Db.query_rows db
      "SELECT run_id, quest, node, path, ref_name, detached, created_ts \
       FROM desks WHERE repo_id = ? AND run_id = ?;"
      [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT run_id ]
  with
  | row :: _ -> Some (record_of_sql row)
  | [] -> None

let load_record run_id =
  if not (valid_run_id run_id) then None
  else
    let from_db = with_desks_read ~default:None (fun db repo_id ->
      load_record_in db ~repo_id run_id) in
    match from_db with
    | Some _ as hit -> hit
    | None ->
        List.find_map (fun d -> load_record_file (Filename.concat d (run_id ^ ".json")))
          (legacy_meta_dirs ())

let json_run_ids_in dir =
  if not (Sys.file_exists dir) then []
  else
    try
      Sys.readdir dir |> Array.to_list
      |> List.filter_map (fun name ->
           let n = String.length name in
           if n > 5 && String.sub name (n - 5) 5 = ".json" then
             Some (String.sub name 0 (n - 5))
           else None)
    with Sys_error _ -> []

let load_records () =
  let seen = Hashtbl.create 16 in
  let db_rows =
    with_desks_read ~default:[] (fun db repo_id ->
        Db.query_rows db
          "SELECT run_id, quest, node, path, ref_name, detached, created_ts \
           FROM desks WHERE repo_id = ? ORDER BY run_id ASC;"
          [ Sqlite3.Data.INT (Int64.of_int repo_id) ]
        |> List.map record_of_sql) in
  List.iter (fun r -> Hashtbl.replace seen r.r_run r) db_rows;
  let add_from dir =
    List.iter (fun run_id ->
      if valid_run_id run_id && not (Hashtbl.mem seen run_id) then
        match load_record_file (Filename.concat dir (run_id ^ ".json")) with
        | Some r -> Hashtbl.replace seen run_id r
        | None -> ())
      (json_run_ids_in dir) in
  List.iter add_from (legacy_meta_dirs ());
  Hashtbl.fold (fun _ r acc -> r :: acc) seen []
  |> List.sort (fun a b -> String.compare a.r_run b.r_run)

let load_all_records () : (string * string * record) list =
  let db_path = Db.resolve_path () in
  if db_path <> ":memory:" && not (Sys.file_exists db_path) then []
  else
    try
      Db.with_db ~path:db_path (fun db ->
          Db.query_rows db
            "SELECT r.name, r.root_path, d.run_id, d.quest, d.node, d.path, d.ref_name, d.detached, d.created_ts \
             FROM desks d JOIN repos r ON r.repo_id = d.repo_id \
             ORDER BY r.name ASC, d.run_id ASC;" []
          |> List.map (fun row ->
               (Db.data_to_str row.(0), Db.data_to_str row.(1), record_of_sql ~offset:2 row)))
    with Db.Error _ | Sqlite3.Error _ | Sys_error _ -> []

(* Insert one desk row exclusively inside BEGIN IMMEDIATE (INSERT OR IGNORE).
   Returns Ok true iff this call created the row; Ok false if run_id existed. *)
let insert_record_in db ~repo_id r =
  let opt_text s = if s = "" then Sqlite3.Data.NULL else Sqlite3.Data.TEXT s in
  Db.exec_params db
    "INSERT OR IGNORE INTO desks \
     (repo_id, run_id, kind, quest, node, path, ref_name, detached, created_ts) \
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);"
    [
      Sqlite3.Data.INT (Int64.of_int repo_id);
      Sqlite3.Data.TEXT r.r_run;
      Sqlite3.Data.TEXT (kind_of_record r);
      opt_text r.r_quest;
      opt_text r.r_node;
      Sqlite3.Data.TEXT r.r_path;
      Sqlite3.Data.TEXT r.r_ref;
      Sqlite3.Data.INT (if r.r_detached then 1L else 0L);
      Sqlite3.Data.INT (Int64.of_int r.r_created);
    ];
  Sqlite3.changes db > 0

let save_record_r r : (bool, cli_err) result =
  let db_path = Db.resolve_path () in
  let repo_root = Repo_store.resolve_main_root (main_root ()) in
  try
    let inserted =
      Db.with_db ~path:db_path (fun db ->
          let repo_id = Repo_store.resolve_repo_id_for_write_in db ~db_path repo_root in
          Db.with_tx_immediate db (fun db -> insert_record_in db ~repo_id r)) in
    Ok inserted
  with
  | Db.Error (code, j) -> Store.cli_error_of_db_error code j
  | Sqlite3.Error m ->
      cli_error Names.e_db_error (`Assoc [ ("detail", json_str m) ]) ("SQLite error: " ^ m) 1

(* Filesystem mutations are outside SQLite. Use one stable per-repository
   advisory lock from the last live identity check through the optional
   cleanup. Closing the descriptor releases it even after interruption. *)
let with_desk_lock ?root f =
  let acquire () =
    try
      let* common = match root with
        | Some root -> common_dir_at root
        | None -> (match common_dir_at (current_root ()) with
            | Ok path -> Ok (try Unix.realpath path with Unix.Unix_error _ -> path)
            | Error _ -> cli_error Names.e_worktree (`Assoc [])
                "Cannot resolve the common Git directory for the desk lock." 1) in
      let dir = Store_db.statusline_cache_dir ~git_common_dir:common in
      Util.mkdir_p dir;
      let fd = Unix.openfile (Filename.concat dir "desks.lock")
        [Unix.O_RDWR;Unix.O_CREAT;Unix.O_CLOEXEC] 0o600 in
      (try Unix.lockf fd Unix.F_LOCK 0; Ok fd
       with Unix.Unix_error (code,fn,arg) -> Unix.close fd; raise (Unix.Unix_error (code,fn,arg)))
    with Unix.Unix_error _ | Sys_error _ ->
      cli_error Names.e_worktree (`Assoc []) "Cannot coordinate desk changes." 1 in
  let* fd = acquire () in
  Fun.protect ~finally:(fun () -> Unix.close fd) f

let delete_record r =
  let run_id = r.r_run in
  let db_path = Db.resolve_path () in
  if db_path = ":memory:" || Sys.file_exists db_path then
    (try
       let repo_root = Repo_store.resolve_main_root (main_root ()) in
       Db.with_db ~path:db_path (fun db ->
           match Repo_store.resolve_repo_id_for_read_in db repo_root with
           | None -> ()
           | Some repo_id ->
               Db.with_tx_immediate db (fun db ->
                   Db.exec_params db
                     "DELETE FROM desks WHERE repo_id=? AND run_id=? AND coalesce(quest,'')=? AND coalesce(node,'')=? AND path=? AND ref_name=? AND detached=? AND created_ts=?"
                     [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT run_id;
                       Sqlite3.Data.TEXT r.r_quest; Sqlite3.Data.TEXT r.r_node;
                       Sqlite3.Data.TEXT r.r_path; Sqlite3.Data.TEXT r.r_ref;
                       Sqlite3.Data.INT (if r.r_detached then 1L else 0L);
                       Sqlite3.Data.INT (Int64.of_int r.r_created) ]))
     with Db.Error _ | Sqlite3.Error _ | Sys_error _ -> ());
  List.iter (fun d ->
    try Unix.unlink (Filename.concat d (run_id ^ ".json")) with Unix.Unix_error _ -> ())
    (legacy_meta_dirs ())

let now_s () = int_of_float (Clock.time ())
let stale_s r = max 0 (now_s () - r.r_created)

let record_json r =
  [("run_id", json_str r.r_run); ("quest", json_str r.r_quest);
   ("node", json_str r.r_node); ("path", json_str r.r_path);
   ("ref", json_str r.r_ref); ("detached", `Bool r.r_detached);
   ("created_ts", `Int r.r_created)]

let live_json_with ?(prefix = []) ~abs_fn ~inspect_target r =
  let base = prefix @ record_json r in
  if not (Sys.file_exists (abs_fn r.r_path)) then
    base @ [("missing", `Bool true); ("orphan", `Bool false)]
  else
    match inspect_info (inspect_target r.r_path) with
    | Ok i ->
        let base = List.filter (fun (k, _) -> k <> "ref" && k <> "detached") base in
        base @ [("ref", json_str i.iref); ("detached", `Bool i.idetached);
                ("dirty", `Bool i.idirty); ("changed_count", `Int i.ichanged);
                ("stale_s", `Int (stale_s r)); ("missing", `Bool false);
                ("orphan", `Bool false)]
    | Error _ ->
        base @ [("missing", `Bool true); ("orphan", `Bool false)]

let live_json r = live_json_with ~abs_fn:abs_path ~inspect_target:Fun.id r

let prepare_verdict r existing =
  let fields = [("ok", `Bool true)] @ record_json r in
  `Assoc (if existing then fields @ [("existing", `Bool true)] else fields)

let do_prepare quest node run_id commit path_override =
  let* () = Store.check_creatable_r quest in
  let* () = Store.check_creatable_r node in
  let* default_path = derive_path quest node run_id in
  match load_record run_id with
  | Some r ->
      if Sys.file_exists (abs_path r.r_path) then Ok (prepare_verdict r true)
      else begin
        (* record outlived its worktree (e.g. reboot wiped /tmp/bp3-desks): prune and rebuild *)
        prune_stale_worktrees_if_needed ();
        let+ _ =
          if r.r_detached then do_create r.r_path None (Some r.r_ref)
          else do_create r.r_path (Some r.r_ref) None in
        prepare_verdict r true
      end
  | None ->
      let path = match path_override with Some p -> p | None -> default_path in
      let branch = Layout.node_branch_short quest (Store.canon_node_id node) in
      let* _ =
        match commit with
        | Some c -> do_create path None (Some c)
        | None -> do_create path (Some branch) None in
      let* i = inspect_info path in
      let r = { r_run = run_id; r_quest = quest; r_node = node; r_path = path;
                r_ref = i.iref; r_detached = i.idetached;
                r_created = now_s () } in
      let+ inserted = save_record_r r in
      if inserted then prepare_verdict r false
      else (match load_record run_id with
            | Some existing -> prepare_verdict existing true
            | None -> prepare_verdict r false)

let grade_identity ~quest ~node ~run_id ~commit =
  let refuse () = cli_error Names.e_worktree (`Assoc ["run_id",json_str run_id])
    "Expected a clean, detached grade desk owned by this review." 1 in
  let* expected = derive_path quest node run_id in
  match load_record run_id with
  | Some r when r.r_quest = quest && r.r_node = node && r.r_path = expected &&
                r.r_detached && r.r_ref = commit ->
      let* i = inspect_info r.r_path in
      let status,rc = git_in r.r_path ["status";"--porcelain";"--untracked-files=all"] in
      let common,code = git_in r.r_path ["rev-parse";"--path-format=absolute";"--git-common-dir"] in
      if i.idirty || not i.idetached || i.iref <> commit || rc <> 0 || status <> "" ||
         code <> 0 || Some (canon common) <> Option.map canon (git_common_dir ()) then refuse ()
      else
        let st = Unix.lstat (Filename.concat r.r_path ".git") in
        if st.st_kind <> Unix.S_REG then refuse () else
        Ok (r,`Assoc ["created",`Int r.r_created; "device",`Int st.st_dev;
          "inode",`Int st.st_ino; "change",`Float st.st_ctime])
  | _ -> refuse ()

let fresh_grade ~quest ~node ~run_id ~commit =
  let refuse () = cli_error Names.e_worktree (`Assoc ["run_id",json_str run_id])
    "Run already exists; never adopt a raw or foreign grade desk." 1 in
  if load_record run_id <> None then refuse () else
  let* prep = do_prepare quest node run_id (Some commit) None in
  if Util.member "existing" prep = `Bool true then refuse ()
  else grade_identity ~quest ~node ~run_id ~commit

(* Node 8: one worktree per quest for a whole induct.
   Record key is quest-<quest>; node field is "(quest)". *)
let quest_run_id quest = "quest-" ^ quest
let draft_run_id slug = "draft-" ^ slug
let map_run_id slug = "map-" ^ slug

let validate_base_opt = function
  | None -> Ok ()
  | Some b ->
      if resolve_commit b = None then cli_not_found "base ref" b
      else Ok ()

let do_prepare_named ?base ~slug ~run_id ~node_label ~path ~branch () =
  let* () = Store.check_creatable_r slug in
  let* () = validate_base_opt base in
  match load_record run_id with
  | Some r ->
      if Sys.file_exists (abs_path r.r_path) then Ok (prepare_verdict r true)
      else begin
        prune_stale_worktrees_if_needed ();
        let+ _ = do_create ?base r.r_path (Some r.r_ref) None in
        prepare_verdict r true
      end
  | None ->
      let* _ = do_create ?base path (Some branch) None in
      let* i = inspect_info path in
      let r = { r_run = run_id; r_quest = slug; r_node = node_label;
                r_path = path; r_ref = i.iref; r_detached = i.idetached;
                r_created = now_s () } in
      let+ inserted = save_record_r r in
      if inserted then prepare_verdict r false
      else (match load_record run_id with
            | Some existing -> prepare_verdict existing true
            | None -> prepare_verdict r false)

let terminal_record quest =
  let path = Layout.quest_desk_dir (repo_desks_dir ()) quest |> abs_path in
  let parent = canon_best (Filename.dirname path) in
  {r_run=quest_run_id quest;r_quest=quest;r_node="(quest)";
   r_path=Filename.concat parent quest;r_ref=Layout.work_branch quest;
   r_detached=false;r_created=now_s ()}

let terminal_conflict r =
  cli_error Names.e_worktree (`Assoc ["path",json_str r.r_path;"branch",json_str r.r_ref])
    "Inspect terminal desk ownership, branch and local changes before retrying." 1

let vacant_terminal ~root r =
  try ignore (Unix.lstat r.r_path); terminal_conflict r
  with Unix.Unix_error (Unix.ENOENT,_,_) ->
    if git_in root ["show-ref";"--verify";"--quiet";"refs/heads/"^r.r_ref]=("",1)
    then Ok () else terminal_conflict r
  | Unix.Unix_error _ -> terminal_conflict r

let terminal_marker = "bp3-terminal"

let terminal_identity ~common ~owner ~head r =
  let git = git_in r.r_path in
  let id = checkout_identity ~common ~owner ~path:r.r_path in
  let expected = "# branch.oid "^head^"\n# branch.head "^r.r_ref in
  if id=None || git ["symbolic-ref";"HEAD"]<>("refs/heads/"^r.r_ref,0) ||
     git ["status";"--porcelain=v2";"--branch";"--untracked-files=all";
          "--ignored";"--ignore-submodules=none"]<>(expected,0)
  then terminal_conflict r else
  match checkout_identity ~common ~owner ~path:r.r_path with
  | Some current when Some current=id -> Ok current
  | _ -> terminal_conflict r

let terminal_ref_lock ~common r = Filename.concat common ("refs/heads/"^r.r_ref^".lock")

let terminal_locks ~common ~admin r =
  [Filename.concat admin "HEAD.lock";Filename.concat admin "index.lock";terminal_ref_lock ~common r]

(* Preserve the allocation identity across loss of the response. Only release
   the Git lock after the desk and start are durable together. *)
let finish_terminal ~common ~owner r =
  let path = r.r_path in
  match checkout_identity ~common ~path ~owner with
  | None ->
      if checkout_identity_with_marker ~marker:terminal_marker ~common ~path ~owner<>None
      then Ok () else terminal_conflict r
  | Some (admin,_,_,_,lock_id) ->
      let src = Filename.concat admin "locked" and dst = Filename.concat admin terminal_marker in
      try
        let inode file = let s = Unix.lstat file in s.st_dev,s.st_ino in
        (try Unix.link ~follow:false src dst with Unix.Unix_error (Unix.EEXIST,_,_) -> ());
        if inode src<>lock_id || inode dst<>lock_id then terminal_conflict r
        else begin
          (* The transaction can commit just before the writer dies. *)
          List.iter (fun path ->
            try if inode path=lock_id then Unix.unlink path
            with Unix.Unix_error (Unix.ENOENT,_,_) -> ())
            (terminal_locks ~common ~admin r);
          if inode src<>lock_id then terminal_conflict r else (Unix.unlink src; Ok ())
        end
      with Unix.Unix_error _ -> terminal_conflict r

(* Hard links to the allocation marker are exclusive Git locks and also
   crash evidence. Under desks.lock a retry can recognize our own links;
   never remove a different inode, even if its contents match. *)
let with_terminal_locks ~common r (admin,_,_,_,lock_id) f =
  let marker = Filename.concat admin "locked" in
  let ours path =
    try let s = Unix.lstat path in s.st_kind=Unix.S_REG && (s.st_dev,s.st_ino)=lock_id
    with Unix.Unix_error _ -> false in
  let lock path next =
    let* () =
      try
        (try Unix.link ~follow:false marker path with Unix.Unix_error (Unix.EEXIST,_,_) -> ());
        if ours path && ours marker then Ok () else terminal_conflict r
      with Unix.Unix_error _ -> terminal_conflict r in
    Fun.protect ~finally:(fun () -> if ours path then Unix.unlink path) next in
  List.fold_right (fun path next () -> lock path next) (terminal_locks ~common ~admin r) f ()

(* Never delete the branch: a foreign checkout can acquire it between
   any occupancy probe and update-ref. Pin the actual loose ref inode, not
   merely its SHA, before retirement. Git replaces it on any ref update. *)
let terminal_receipt ~common ~owner =
  Filename.concat common ("bp3-terminal-" ^ Digest.to_hex (Digest.string owner))

let same_regular a b =
  let x = Unix.lstat a and y = Unix.lstat b in
  x.st_kind=Unix.S_REG && x.st_dev=y.st_dev && x.st_ino=y.st_ino

let pin_file r src dest =
  try
    (try Unix.link ~follow:false src dest with Unix.Unix_error (Unix.EEXIST,_,_) -> ());
    if same_regular src dest then Ok () else terminal_conflict r
  with Unix.Unix_error _ -> terminal_conflict r

let archive_registration ~common ~receipt r =
  let pin = Filename.concat receipt "gitdir" in
  let registrations = Filename.concat common "worktrees" in
  try
    let matches name =
      let admin = Filename.concat registrations name in
      try same_regular pin (Filename.concat admin "gitdir")
      with Unix.Unix_error (Unix.ENOENT,_,_) -> false in
    let entries = try Array.to_list (Sys.readdir registrations)
      with Sys_error _ as e ->
        (try ignore (Unix.lstat registrations); raise e
         with Unix.Unix_error (Unix.ENOENT,_,_) -> []) in
    match List.filter matches entries with
    | [] -> Ok ()
    | [name] ->
        let admin = Filename.concat registrations name in
        let archive = Filename.temp_dir ~temp_dir:receipt ~perms:0o700 "retired-" "" in
        if Sys.file_exists r.r_path || not (matches name) ||
           String.trim (read_file_or pin "")<>Filename.concat r.r_path ".git"
        then terminal_conflict r else begin
          Unix.rename admin (Filename.concat archive "registration");
          Ok ()
        end
    | _ -> terminal_conflict r
  with Unix.Unix_error _ | Sys_error _ -> terminal_conflict r

let retire_terminal ~root ~common ~owner ~identity ~check r =
  let admin,_,_,_,_ = identity and path = r.r_path in
  let receipt = terminal_receipt ~common ~owner in
  let* dir =
    try
      (try Unix.mkdir receipt 0o700 with Unix.Unix_error (Unix.EEXIST,_,_) -> ());
      if (Unix.lstat receipt).st_kind<>Unix.S_DIR then terminal_conflict r else
      Ok (Filename.temp_dir ~temp_dir:(Filename.dirname path) ~perms:0o700 ".terminal-" "")
    with Sys_error _ | Unix.Unix_error _ -> terminal_conflict r in
  let* () = pin_file r (Filename.concat common ("refs/heads/"^r.r_ref))
    (Filename.concat receipt "branch") in
  let* () =
    try
      let staging = Filename.temp_dir ~temp_dir:receipt ~perms:0o700 "pending-" "" in
      let retain name =
        let pin = Filename.concat staging name in
        let* () = pin_file r (Filename.concat admin name) pin in
        Unix.rename pin (Filename.concat receipt name);
        Ok () in
      let* () = retain "gitdir" in
      let* () = retain "locked" in
      Unix.rmdir staging;
      Ok ()
    with Sys_error _ | Unix.Unix_error _ -> terminal_conflict r in
  let* () = retire_review ~root ~path ~dir ~identity ~check in
  archive_registration ~common ~receipt r

let retained_branch ~root ~common ~receipt ~head r =
  let refname = "refs/heads/"^r.r_ref in
  try
    if git_in root ["rev-parse";"--verify";refname]=(head,0) &&
       (Unix.lstat receipt).st_kind=Unix.S_DIR &&
       same_regular (Filename.concat receipt "branch") (Filename.concat common refname)
    then Ok () else terminal_conflict r
  with Unix.Unix_error _ -> terminal_conflict r

(* Loss after retirement leaves the old shared ref lock outside the
   archived registration. Its reservation link survives that move. *)
let recover_terminal_lock ~common ~owner ~receipt r =
  let marker = Filename.concat receipt "locked" and lock = terminal_ref_lock ~common r in
  try
    ignore (Unix.lstat lock);
    if same_regular marker lock && String.trim (read_file_or marker "")=owner &&
       same_regular marker lock then (Unix.unlink lock; Ok ())
    else terminal_conflict r
  with Unix.Unix_error (Unix.ENOENT,_,_) -> Ok ()
     | Unix.Unix_error _ -> terminal_conflict r

let allocate_terminal ~root ~common ~owner ~head ~retained r =
  let receipt = terminal_receipt ~common ~owner in
  let* args = if not retained then
    let+ () = vacant_terminal ~root r in ["-b";r.r_ref;r.r_path;head]
  else
    let* () = retained_branch ~root ~common ~receipt ~head r in
    let* () = recover_terminal_lock ~common ~owner ~receipt r in
    let+ () = archive_registration ~common ~receipt r in
    [r.r_path;r.r_ref] in
  if git_in_ok root (["worktree";"add";"--quiet";"--lock";"--reason";owner] @ args)
  then Ok () else terminal_conflict r

let prepare_terminal ~root ~owner ~head ~started ~prior ~record r =
  let* common = common_dir_at root in
  match started,prior with
  | true,Some prior when {prior with r_created=r.r_created}=r ->
      let* () = finish_terminal ~common ~owner r in
      if git_in r.r_path ["symbolic-ref";"HEAD"]=("refs/heads/"^r.r_ref,0)
      then Ok (prior,false) else terminal_conflict r
  | true,_ | false,Some _ -> terminal_conflict r
  | false,None ->
      let path = r.r_path in
      let receipt = terminal_receipt ~common ~owner in
      let fresh = not (Sys.file_exists path) in
      let* retained =
        try ignore (Unix.lstat receipt); Ok true
        with Unix.Unix_error (Unix.ENOENT,_,_) -> Ok false
           | Unix.Unix_error _ -> terminal_conflict r in
      let* () = if not fresh then Ok () else
        allocate_terminal ~root ~common ~owner ~head ~retained r in
      let check () =
        let* identity = terminal_identity ~common ~owner ~head r in
        let+ () = if retained then retained_branch ~root ~common ~receipt ~head r else Ok () in
        identity in
      let* identity = check () in
      let* () = with_terminal_locks ~common r identity (fun () ->
        let validate () =
          let* current = check () in
          if current=identity then Ok () else terminal_conflict r in
        match record validate with
        | Ok () -> Ok ()
        | Error err when fresh ->
            let* () = retire_terminal ~root ~common ~owner ~identity ~check r in
            let* () = retained_branch ~root ~common ~receipt ~head r in
            Error err
        | Error err -> Error err) in
      let+ () = finish_terminal ~common ~owner r in
      r,true

let do_prepare_quest ?base quest =
  do_prepare_named ?base ~slug:quest ~run_id:(quest_run_id quest)
    ~node_label:"(quest)"
    ~path:(Layout.quest_desk_dir (repo_desks_dir ()) quest)
    ~branch:(Layout.work_branch quest) ()

let do_prepare_map ?base slug =
  do_prepare_named ?base ~slug ~run_id:(map_run_id slug)
    ~node_label:"(map)"
    ~path:(Layout.map_desk_dir (repo_desks_dir ()) slug)
    ~branch:(Layout.map_branch slug) ()

let do_prepare_draft slug =
  do_prepare_named ~slug ~run_id:(draft_run_id slug)
    ~node_label:"(draft)"
    ~path:(Layout.draft_desk_dir (repo_desks_dir ()) slug)
    ~branch:(Layout.draft_branch slug) ()

let do_check run_id =
  let* r =
    match load_record run_id with
    | Some r -> Ok r
    | None -> cli_not_found "run" run_id in
  let* () =
    if not (Sys.file_exists (abs_path r.r_path)) then
      cli_error Names.e_not_found
        (`Assoc [("run_id", json_str run_id); ("path", json_str r.r_path)])
        "Recorded worktree is missing on disk." 2
    else Ok () in
  let+ i = inspect_info r.r_path in
  let stored = List.filter (fun (k, _) -> k <> "ref" && k <> "detached")
    (record_json r) in
  `Assoc ([("ok", `Bool true)] @ stored @
          [("ref", json_str i.iref); ("detached", `Bool i.idetached);
           ("dirty", `Bool i.idirty); ("changed_count", `Int i.ichanged);
           ("stale_s", `Int (stale_s r))])

let release_record r force =
  let p = abs_path r.r_path in
  if Sys.file_exists p then
    match do_remove r.r_path force with
    | Ok _ ->
        delete_record r;
        Ok (`Assoc ([("ok", `Bool true); ("released", `Bool true);
                     ("removed", `Bool true)] @ record_json r))
    | Error ce when ce.ce_code = Names.e_worktree && not (Sys.file_exists p) ->
        (* Ticket #54: git worktree remove deleted the desk directory, then
           failed pruning .git/worktrees/<name> (e.g. read-only sandbox).
           Delete the SQLite desk row and prune empty parents so no ghost
           desk leaks, and report metadata_pending honestly. *)
        delete_record r;
        ignore (prune_desk_empty_parents r.r_path);
        Ok (`Assoc ([("ok", `Bool true); ("released", `Bool true);
                     ("removed", `Bool true); ("metadata_pending", `Bool true);
                     ("warning",
                      json_str "W_WORKTREE_METADATA_PENDING: desk directory removed and desk record released, but .git/worktrees metadata could not be pruned in this sandbox; run `bp3 harness desk prune` when writable.")]
                    @ record_json r))
    | Error ce -> Error ce
  else begin
    delete_record r;
    ignore (prune_git_worktrees ~mr:(main_root ()));
    ignore (prune_desk_empty_parents r.r_path);
    Ok (`Assoc ([("ok", `Bool true); ("released", `Bool true);
                 ("removed", `Bool false); ("missing", `Bool true)]
                @ record_json r))
  end

(* Delete local [branch] via `git branch -d` (never -D) only when it exists,
   is merged into [target] (or [assume_merged] during --dry-run preview),
   and no worktree outside [exclude_paths] holds it checked out. *)
let branch_exists_in mr br =
  match Git_discover.discover mr with
  | Some info ->
      if Git_discover.resolve_branch info br <> None then true
      else if Sys.file_exists (Filename.concat info.common_dir "reftable") then
        git_in_ok mr [ "rev-parse"; "--verify"; "-q"; "refs/heads/" ^ br ^ "^{commit}" ]
      else false
  | None -> false

let delete_merged_branch ?(exclude_paths = []) ?(assume_merged = false)
    ~branch ~target ~dry_run () =
  let mr = main_root () in
  let br_ref = "refs/heads/" ^ branch in
  let tgt_ref = "refs/heads/" ^ target in
  let c_excl = List.map canon_best exclude_paths in
  if not (branch_exists_in mr branch) then
    false
  else
    let remaining_holders =
      worktrees_holding_branch branch
      |> List.filter (fun p -> not (List.mem p c_excl)) in
    if remaining_holders <> [] then false
    else if (not assume_merged)
            && not (git_in_ok mr [ "merge-base"; "--is-ancestor"; br_ref; tgt_ref ]) then
      false
    else if dry_run then true
    else git_in_ok mr [ "branch"; "-d"; branch ]

type cleanup_acc = {
  c_released : string list;
  c_released_paths : string list;
  c_kept : (string * string * string) list;
  c_warnings : string list;
  c_saw_missing : bool;
}

let add_warn_unique w ws = if List.mem w ws then ws else w :: ws

let inspect_desk_state path =
  let ap = abs_path path in
  if not (Sys.file_exists ap) then Release.Desk_missing
  else
    match inspect_info path with
    | Ok i -> if i.idirty then Release.Desk_dirty else Release.Desk_clean
    | Error _ -> Release.Desk_corrupt

(* Shared fail-safe post-release desk cleanup: release clean or missing desks,
   preserve dirty desks with W_DESK_DIRTY_KEPT, prune stale git worktree
   registrations after missing desks, and delete the merged local branch. *)
let cleanup_records ~records ~branch ~target ~source_tip ~dry_run =
  let init = {
    c_released = []; c_released_paths = [];
    c_kept = []; c_warnings = []; c_saw_missing = false;
  } in
  let acc =
    List.fold_left (fun acc r ->
      let ap = abs_path r.r_path in
      let state = inspect_desk_state r.r_path in
      match Release.classify_desk_cleanup state with
      | Release.Keep_desk { reason; warning } ->
          { acc with
            c_kept = (r.r_run, r.r_path, reason) :: acc.c_kept;
            c_warnings = add_warn_unique warning acc.c_warnings }
      | Release.Release_desk ->
          if state = Release.Desk_missing then begin
            if not dry_run then
              (try delete_record r; ignore (prune_desk_empty_parents r.r_path)
               with Sys_error _ | Unix.Unix_error _ -> ());
            { acc with
              c_saw_missing = true;
              c_released = r.r_run :: acc.c_released;
              c_released_paths = ap :: acc.c_released_paths }
          end else if dry_run then
            { acc with
              c_released = r.r_run :: acc.c_released;
              c_released_paths = ap :: acc.c_released_paths }
          else
            match release_record r false with
            | Ok _ ->
                { acc with
                  c_released = r.r_run :: acc.c_released;
                  c_released_paths = ap :: acc.c_released_paths }
            | Error _ ->
                { acc with
                  c_kept = (r.r_run, r.r_path, "cleanup_failed") :: acc.c_kept;
                  c_warnings = add_warn_unique "W_DESK_CLEANUP_FAILED" acc.c_warnings })
      init records in
  let mr = main_root () in
  let warnings =
    if acc.c_saw_missing && not dry_run then
      match prune_git_worktrees ~mr with
      | Some w -> add_warn_unique w.pw_code acc.c_warnings
      | None -> acc.c_warnings
    else acc.c_warnings in
  let assume_merged =
    dry_run
    && git_in_ok mr [ "merge-base"; "--is-ancestor"; "refs/heads/" ^ branch; source_tip ] in
  let branch_deleted =
    delete_merged_branch
      ~exclude_paths:(if dry_run then acc.c_released_paths else [])
      ~assume_merged ~branch ~target ~dry_run () in
  (List.rev acc.c_released, List.rev acc.c_kept, branch_deleted, List.rev warnings)

(* Post-release quest cleanup (clean.1). *)
let cleanup_quest ~quest ~target ~source_tip ~dry_run =
  let cleanup () =
    let records = load_records () |> List.filter (fun r -> r.r_quest = quest) in
    cleanup_records ~records ~branch:(Layout.work_branch quest) ~target ~source_tip ~dry_run in
  if dry_run then cleanup () else
    match with_desk_lock (fun () -> Ok (cleanup ())) with
    | Ok result -> result
    | Error _ -> [],[],false,["W_DESK_CLEANUP_FAILED"]

(* Post-release map cleanup (map.3). *)
let cleanup_map ~slug ~target ~source_tip ~dry_run =
  let records =
    match load_record (map_run_id slug) with
    | Some r -> [ r ]
    | None -> [] in
  cleanup_records ~records ~branch:(Layout.map_branch slug) ~target ~source_tip ~dry_run

let do_release_quest quest =
  let* () = Store.check_slug_r quest in
  let* r =
    match load_record (quest_run_id quest) with
    | Some r -> Ok r
    | None -> cli_not_found "quest worktree" quest in
  release_record r false

let do_release_map slug force =
  let* () = Store.check_slug_r slug in
  let* r =
    match load_record (map_run_id slug) with
    | Some r -> Ok r
    | None -> cli_not_found "map worktree" slug in
  release_record r force

let do_release_draft slug force =
  let* () = Store.check_slug_r slug in
  let* r =
    match load_record (draft_run_id slug) with
    | Some r -> Ok r
    | None -> cli_not_found "draft worktree" slug in
  release_record r force

let detect_target_branch = function
  | Some b ->
      if ref_tip ("refs/heads/" ^ b) = None then cli_not_found "branch" b
      else Ok (Some b)
  | None ->
      if ref_tip "refs/heads/master" <> None then Ok (Some "master")
      else if ref_tip "refs/heads/main" <> None then Ok (Some "main")
      else Ok None

let target_status target_opt =
  let+ detected = detect_target_branch target_opt in
  match detected with
  | None -> (None, [], None)
  | Some target ->
      let wts =
        worktree_branch_pairs ()
        |> List.filter_map (fun (p, br_opt) ->
             match br_opt with
             | Some b when b = target && Sys.file_exists p -> Some p
             | _ -> None) in
      let dirty_wt =
        List.find_opt (fun p ->
          match inspect_info p with
          | Ok i -> i.idirty
          | Error _ -> false) wts in
      (Some target, wts, dirty_wt)

let finalize_land_draft ~slug ~branch ~target ~landed_tip ~rebased ~attempts
    ~conductor_path ~delete_branch release_res =
  match release_res with
  | Ok _ ->
      let branch_deleted = delete_branch () in
      Ok (`Assoc [("ok", `Bool true);
                  ("draft", json_str slug);
                  ("branch", json_str branch);
                  ("target", json_str target);
                  ("commit", json_str landed_tip);
                  ("rebased", `Bool rebased);
                  ("attempts", `Int attempts);
                  ("landed", `Bool true);
                  ("released", `Bool true);
                  ("branch_deleted", `Bool branch_deleted);
                  ("conductor_path", json_str conductor_path)])
  | Error e ->
      cli_error e.ce_code
        (`Assoc [("draft", json_str slug);
                 ("branch", json_str branch);
                 ("target", json_str target);
                 ("commit", json_str landed_tip);
                 ("rebased", `Bool rebased);
                 ("attempts", `Int attempts);
                 ("landed", `Bool true);
                 ("released", `Bool false);
                 ("branch_deleted", `Bool false);
                 ("conductor_path", json_str conductor_path);
                 ("detail", json_str e.ce_guidance)])
        ("Draft landed on " ^ target ^ " at " ^ landed_tip ^
         ", but desk cleanup failed; run bp3 harness desk release --draft " ^
         slug ^ " --force.") 1

let do_land_draft slug target_opt =
  let* () = Store.check_slug_r slug in
  let run_id = draft_run_id slug in
  let* r =
    match load_record run_id with
    | Some r -> Ok r
    | None -> cli_not_found "draft worktree" slug in
  let draft_path = abs_path r.r_path in
  let* () =
    if not (Sys.file_exists draft_path) then
      cli_error Names.e_not_found (`Assoc [("draft", json_str slug); ("path", json_str r.r_path)])
        "Recorded draft worktree is missing on disk." 2
    else Ok () in
  let* dinfo = inspect_info r.r_path in
  let* () =
    if dinfo.idirty then
      cli_error Names.e_dirty_tree
        (`Assoc [("path", json_str r.r_path); ("changed_count", `Int dinfo.ichanged)])
        "Draft worktree is dirty; commit your draft before landing." 1
    else Ok () in
  let branch = Layout.draft_branch slug in
  let* () =
    if dinfo.idetached || dinfo.iref <> branch then
      cli_error Names.e_not_ready
        (`Assoc [("draft", json_str slug); ("expected_branch", json_str branch);
                 ("actual_ref", json_str dinfo.iref)])
        ("Draft desk is on " ^ dinfo.iref ^ ", expected " ^ branch ^ ".") 1
    else Ok () in
  let mr = main_root () in
  let max_attempts = 3 in
  let rec try_cas attempt rebased =
    let* (target_res, target_wts, dirty_wt) = target_status target_opt in
    let* target =
      match target_res with
      | Some b -> Ok b
      | None -> cli_not_found "branch" (Option.value target_opt ~default:"master") in
    let* () =
      match dirty_wt with
      | Some dw ->
          cli_error Names.e_dirty_tree (`Assoc [("path", json_str dw)])
            ("Target worktree is dirty (" ^ dw ^ "); commit or clean it before landing.") 1
      | None -> Ok () in
    let target_ref = "refs/heads/" ^ target in
    let* old_target =
      match ref_tip target_ref with
      | Some s -> Ok s
      | None -> cli_not_found "branch" target in
    let draft_ref = "refs/heads/" ^ branch in
    let* draft_tip =
      match ref_tip draft_ref with
      | Some s -> Ok s
      | None -> cli_not_found "branch" branch in
    let ahead_s, ahead_code = git_in mr ["rev-list"; "--count"; old_target ^ ".." ^ draft_tip] in
    let ahead = if ahead_code = 0 then Option.value (int_of_string_opt (String.trim ahead_s)) ~default:0 else 0 in
    let* () =
      if ahead <= 0 then
        cli_error Names.e_not_ready
          (`Assoc [("draft", json_str slug); ("target", json_str target); ("commits_ahead", `Int 0)])
          ("Draft branch " ^ branch ^ " has no commits ahead of " ^ target ^ "; commit your draft or release it.") 1
      else Ok () in
    let* (draft_tip, rebased) =
      if is_ancestor old_target draft_tip then Ok (draft_tip, rebased)
      else
        let* () =
          if run_status ["git"; "-C"; draft_path; "rebase"; old_target] <> 0 then begin
            ignore (run_status ["git"; "-C"; draft_path; "rebase"; "--abort"]);
            invalidate_ref_caches ();
            cli_error Names.e_merge_conflict
              (`Assoc [("draft", json_str slug); ("branch", json_str branch); ("target", json_str target)])
              ("Rebase of " ^ branch ^ " onto " ^ target ^ " conflicted (aborted cleanly); resolve conflicts in " ^ r.r_path ^ " and retry.") 1
          end else Ok () in
        invalidate_ref_caches ();
        match ref_tip draft_ref with
        | Some s -> Ok (s, true)
        | None -> cli_not_found "branch" branch in
    !Gitx.write_guard ();
    let moved =
      run_status (git [ "update-ref"; target_ref; draft_tip; old_target ]) = 0
    in
    if moved then begin
      invalidate_ref_caches ();
      List.iter (fun wt ->
        ignore (run_status ["git"; "-C"; wt; "reset"; "--hard"; "--quiet"; "HEAD"])
      ) target_wts;
      Ok (target, draft_tip, attempt, rebased)
    end else begin
      invalidate_ref_caches ();
      if attempt >= max_attempts then
        cli_error Names.e_stale_world
          (`Assoc [("draft", json_str slug); ("target", json_str target); ("attempts", `Int attempt)])
          ("Target branch " ^ target ^ " moved concurrently across " ^ string_of_int attempt ^ " CAS attempts; retry.") 1
      else try_cas (attempt + 1) rebased
    end in
  let* (target, landed_tip, attempts, rebased) = try_cas 1 false in
  finalize_land_draft ~slug ~branch ~target ~landed_tip ~rebased ~attempts
    ~conductor_path:mr
    ~delete_branch:(fun () ->
      run_status ["git"; "-C"; mr; "update-ref"; "-d"; "refs/heads/" ^ branch; landed_tip] = 0)
    (release_record r false)

let do_release run_id force =
  let* r =
    match load_record run_id with
    | Some r -> Ok r
    | None -> cli_not_found "run" run_id in
  release_record r force

let do_exit force =
  let cwd = canon (Sys.getcwd ()) in
  let records = load_records () in
  let inside r =
    let p = canon (abs_path r.r_path) in
    cwd = p || (String.length cwd > String.length p
                && String.sub cwd 0 (String.length p + 1) = p ^ "/") in
  match List.find_opt inside records with
  | None ->
      cli_error Names.e_not_found (`Assoc [("cwd", json_str cwd)])
        "Current directory is not inside a registered worktree." 2
  | Some r ->
      let+ v = release_record r force in
      (match v with
       | `Assoc fs ->
           `Assoc ((List.filter (fun (k, _) -> k <> "ok") fs)
                   @ [("ok", `Bool true);
                      ("conductor_path", json_str (main_root ()))])
       | other -> other)

(* Orphans: worktrees under the repo's central desk dir (or legacy
   .bp3/worktrees/) with no record. Quest/node/run are read back
   from the derived path. *)
let build_orphan ~run_id ~quest ~node ~shown ~inspect_target =
  let live =
    match inspect_info inspect_target with
    | Ok i ->
        [("ref", json_str i.iref); ("detached", `Bool i.idetached);
         ("dirty", `Bool i.idirty); ("changed_count", `Int i.ichanged)]
    | Error _ -> [("missing", `Bool true)] in
  Some (quest, `Assoc ([("run_id", json_str run_id); ("quest", json_str quest);
                        ("node", json_str node); ("path", json_str shown);
                        ("orphan", `Bool true); ("missing", `Bool false);
                        ("stale_s", `Int 0)] @ live))

let orphan_entry abs =
  let c_abs = canon abs in
  let repo_dir = repo_desks_dir () in
  let c_repo_dir = canon repo_dir in
  match Util.strip_prefix ~prefix:(c_repo_dir ^ "/") c_abs with
  | Some rel ->
      (match String.split_on_char '/' rel with
       | [sub; q; e; r] when sub = Layout.runs_desks_subdir ->
           let shown = Layout.run_desk_dir repo_dir q e r in
           build_orphan ~run_id:r ~quest:q ~node:e ~shown ~inspect_target:abs
       | [sub; q] when sub = Layout.quests_desks_subdir ->
           let shown = Layout.quest_desk_dir repo_dir q in
           build_orphan ~run_id:(quest_run_id q) ~quest:q ~node:"(quest)"
             ~shown ~inspect_target:abs
       | [sub; d] when sub = Layout.drafts_desks_subdir ->
           let shown = Layout.draft_desk_dir repo_dir d in
           build_orphan ~run_id:(draft_run_id d) ~quest:d ~node:"(draft)"
             ~shown ~inspect_target:abs
       | _ -> None)
  | None ->
      let legacy_prefix = main_root () ^ "/" ^ Layout.legacy_desks_root ^ "/" in
      (match Util.strip_prefix ~prefix:legacy_prefix c_abs with
       | Some rel ->
           (match String.split_on_char '/' rel with
            | [q; e; r] ->
                let shown = String.concat "/" [Layout.legacy_desks_root; q; e; r] in
                build_orphan ~run_id:r ~quest:q ~node:e ~shown ~inspect_target:abs
            | [q] ->
                let shown = Layout.legacy_desks_root ^ "/" ^ q in
                build_orphan ~run_id:(quest_run_id q) ~quest:q ~node:"(quest)"
                  ~shown ~inspect_target:abs
            | _ -> None)
       | None -> None)

let live_json_for ~repo_root ~repo_name r =
  let resolve p = if Filename.is_relative p then Filename.concat repo_root p else p in
  live_json_with
    ~prefix:[ ("repo", json_str repo_name); ("repo_root", json_str repo_root) ]
    ~abs_fn:resolve ~inspect_target:resolve r

let do_list_all quest_filter =
  let rows =
    load_all_records ()
    |> List.filter (fun (_, _, r) ->
         match quest_filter with None -> true | Some q -> r.r_quest = q) in
  Ok (`Assoc [
    ("ok", `Bool true);
    ("all", `Bool true);
    ("worktrees", `List (List.map (fun (repo_name, repo_root, r) ->
      `Assoc (live_json_for ~repo_root ~repo_name r)) rows));
  ])

let do_list quest_filter =
  let records = load_records () in
  let shown_records = List.filter
    (fun r -> match quest_filter with None -> true | Some q -> r.r_quest = q)
    records in
  let recorded = List.map (fun r -> canon (abs_path r.r_path)) records in
  let wt_paths =
    let out, code = git_out ["worktree"; "list"; "--porcelain"] in
    if code <> 0 then []
    else List.filter_map (fun ln -> Util.strip_prefix ~prefix:"worktree " ln)
           (String.split_on_char '\n' out) in
  let orphans = List.filter_map (fun p ->
    if List.mem (canon p) recorded then None
    else match orphan_entry p with
      | Some (q, j) ->
          (match quest_filter with
           | Some f when f <> q -> None | _ -> Some j)
      | None -> None) wt_paths in
  let+ (t_opt, _, dirty_opt) = target_status None in
  `Assoc [("ok", `Bool true);
          ("worktrees", `List (List.map (fun r -> `Assoc (live_json r))
                                 shown_records @ orphans));
          ("target_branch", (match t_opt with Some b -> json_str b | None -> `Null));
          ("target_dirty", `Bool (dirty_opt <> None))]

(* ---------- dispatch ---------- *)
let parse_create_flags args =
  let rec loop branch commit = function
    | [] -> Ok (branch, commit)
    | "--branch" :: v :: rest ->
        if branch <> None then cli_usage "duplicate flag --branch"
        else loop (Some v) commit rest
    | "--commit" :: v :: rest ->
        if commit <> None then cli_usage "duplicate flag --commit"
        else loop branch (Some v) rest
    | ["--branch"] | ["--commit"] -> cli_usage "flag needs a value"
    | f :: _ -> cli_usage ("unknown flag: " ^ f) in
  loop None None args

let parse_force args =
  let rec loop force = function
    | [] -> Ok force
    | "--force" :: rest ->
        if force then cli_usage "duplicate flag --force"
        else loop true rest
    | f :: _ -> cli_usage ("unknown flag: " ^ f) in
  loop false args

(* Bookkeeping verbs address worktrees by Run ID only;
   a raw path is never their primary input. --run and a
   single positional Run ID are the same handle. *)
let parse_run_flag args =
  let rec loop run force = function
    | [] -> Ok (run, force)
    | "--run" :: v :: rest ->
        if run <> None then cli_usage "duplicate flag --run"
        else loop (Some v) force rest
    | "--force" :: rest ->
        if force then cli_usage "duplicate flag --force"
        else loop run true rest
    | ["--run"] -> cli_usage "--run needs a value"
    | v :: rest when String.length v < 2 || v.[0] <> '-' ->
        if run <> None then cli_usage "worktree verb takes one Run ID"
        else loop (Some v) force rest
    | f :: _ -> cli_usage ("unknown flag: " ^ f) in
  loop None false args

let parse_prepare_flags args =
  let rec loop run commit path = function
    | [] -> Ok (run, commit, path)
    | "--run" :: v :: rest ->
        if run <> None then cli_usage "duplicate flag --run"
        else loop (Some v) commit path rest
    | "--commit" :: v :: rest ->
        if commit <> None then cli_usage "duplicate flag --commit"
        else loop run (Some v) path rest
    | "--path" :: v :: rest ->
        if path <> None then cli_usage "duplicate flag --path"
        else loop run commit (Some v) rest
    | ["--run"] | ["--commit"] | ["--path"] -> cli_usage "flag needs a value"
    | v :: rest when String.length v < 2 || v.[0] <> '-' ->
        if run <> None then cli_usage "worktree prepare takes one Run ID"
        else loop (Some v) commit path rest
    | f :: _ -> cli_usage ("unknown flag: " ^ f) in
  loop None None None args

let parse_list_flags ?(stdout_is_tty = Db.stdout_is_tty ()) args =
  let rec loop quest all_repos fmt_opt args =
    match Db.split_opt_value "--format" args with
    | Some (Error msg) -> cli_usage msg
    | Some (Ok (v, rest)) ->
        if fmt_opt <> None then cli_usage "duplicate flag --format"
        else loop quest all_repos (Some v) rest
    | None ->
        (match args with
         | [] ->
             (match Db.resolve_format ~allowed:[ "json"; "table"; "list" ] ~stdout_is_tty fmt_opt with
              | Ok fmt -> Ok (quest, all_repos, fmt)
              | Error msg -> cli_usage msg)
         | "--quest" :: v :: rest ->
             if quest <> None then cli_usage "duplicate flag --quest"
             else loop (Some v) all_repos fmt_opt rest
         | "--all" :: rest ->
             if all_repos then cli_usage "duplicate flag --all"
             else loop quest true fmt_opt rest
         | ["--quest"] -> cli_usage "--quest needs a value"
         | f :: _ -> cli_usage ("unknown flag: " ^ f)) in
  loop None false None args

let render_list_table = function
  | `Assoc fs ->
      let is_all =
        match List.assoc_opt "all" fs with Some (`Bool true) -> true | _ -> false in
      let wts =
        match List.assoc_opt "worktrees" fs with Some (`List xs) -> xs | _ -> [] in
      let str_of m k =
        match List.assoc_opt k m with Some (`String s) -> s | _ -> "-" in
      let state_of m =
        match List.assoc_opt "missing" m, List.assoc_opt "dirty" m, List.assoc_opt "changed_count" m with
        | Some (`Bool true), _, _ -> "missing"
        | _, Some (`Bool true), Some (`Int n) -> Printf.sprintf "dirty(%d)" n
        | _, Some (`Bool true), _ -> "dirty"
        | _, Some (`Bool false), _ -> "clean"
        | _ -> "-" in
      let headers =
        if is_all then [ "REPO"; "RUN_ID"; "QUEST"; "NODE"; "REF"; "STATE"; "PATH" ]
        else [ "RUN_ID"; "QUEST"; "NODE"; "REF"; "STATE"; "PATH" ] in
      let rows =
        List.filter_map (function
          | `Assoc m ->
              let base = [
                str_of m "run_id"; str_of m "quest"; str_of m "node";
                str_of m "ref"; state_of m; str_of m "path";
              ] in
              Some (if is_all then str_of m "repo" :: base else base)
          | _ -> None) wts in
      let tbl = Db.format_table headers rows in
      let target_line =
        match List.assoc_opt "target_branch" fs, List.assoc_opt "target_dirty" fs with
        | Some tb_j, Some (`Bool td) ->
            let tb = match tb_j with `String s -> s | _ -> "-" in
            Printf.sprintf "target: %s (target_dirty: %b)\n" tb td
        | _ -> "" in
      target_line ^ tbl
  | other -> Yojson.Safe.to_string other ^ "\n"

let render_list_ids = function
  | `Assoc fs ->
      let wts =
        match List.assoc_opt "worktrees" fs with Some (`List xs) -> xs | _ -> [] in
      let ids =
        List.filter_map (function
          | `Assoc m ->
              (match List.assoc_opt "run_id" m with Some (`String s) -> Some s | _ -> None)
          | _ -> None) wts in
      Db.format_list ids
  | _ -> ""

let parse_draft_release_flags args =
  let rec loop draft force = function
    | [] ->
        (match draft with
         | Some s -> Ok (s, force)
         | None -> cli_usage "worktree release --draft needs a slug")
    | "--draft" :: v :: rest ->
        if draft <> None then cli_usage "duplicate flag --draft"
        else loop (Some v) force rest
    | ["--draft"] -> cli_usage "--draft needs a value"
    | "--force" :: rest ->
        if force then cli_usage "duplicate flag --force"
        else loop draft true rest
    | f :: _ -> cli_usage ("unknown flag: " ^ f) in
  loop None false args

let parse_draft_land_flags args =
  let rec loop draft target = function
    | [] ->
        (match draft with
         | Some s -> Ok (s, target)
         | None -> cli_usage "worktree land needs --draft <slug>")
    | "--draft" :: v :: rest ->
        if draft <> None then cli_usage "duplicate flag --draft"
        else loop (Some v) target rest
    | ["--draft"] -> cli_usage "--draft needs a value"
    | "--target" :: v :: rest ->
        if target <> None then cli_usage "duplicate flag --target"
        else loop draft (Some v) rest
    | ["--target"] -> cli_usage "--target needs a value"
    | f :: _ -> cli_usage ("unknown flag: " ^ f) in
  loop None None args

let parse_prune_flags args =
  let rec loop dry_run = function
    | [] -> Ok dry_run
    | "--dry-run" :: rest ->
        if dry_run then cli_usage "duplicate flag --dry-run"
        else loop true rest
    | f :: _ -> cli_usage ("unknown flag: " ^ f) in
  loop false args

let default_target_branch () =
  let mr = main_root () in
  if branch_exists_in mr "master" then "master"
  else if branch_exists_in mr "main" then "main"
  else "master"

let book_status_is_terminal ~target ~rel =
  let mr = main_root () in
  let raw =
    match git_in mr [ "show"; "refs/heads/" ^ target ^ ":" ^ rel ] with
    | (out, 0) when out <> "" -> Some out
    | _ ->
        let p = Filename.concat mr rel in
        if Sys.file_exists p && not (Sys.is_directory p) then
          let s = read_file_or p "" in
          if s = "" then None else Some s
        else None in
  match Quest_spec.resolve_status_json raw with
  | Some s -> s = Names.st_landed || s = "canceled"
  | None -> false

let quest_is_terminal ~quest ~target =
  if quest = "" then false
  else
    match Store.fold_quest quest with
    | Some (_, qs, _, _, _) when qs.st = Names.st_landed || qs.st = Names.st_deleted -> true
    | _ ->
        let rel_json = Layout.quest_dir quest ^ "/" ^ Layout.quest_json_file in
        book_status_is_terminal ~target ~rel:rel_json

let map_status_in_db ~slug =
  if slug = "" then None
  else
    with_desks_read ~default:None (fun db repo_id ->
        match
          Db.query_rows db
            "SELECT status FROM maps WHERE repo_id = ? AND slug = ?;"
            [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT slug ]
        with
        | row :: _ -> Db.data_to_str_opt row.(0)
        | [] -> None)

let map_is_terminal ~slug ~target =
  if slug = "" then false
  else
    match map_status_in_db ~slug with
    | Some s -> s = Names.st_landed || s = "canceled"
    | None ->
        let rel_json = Layout.maps_dir ^ "/" ^ slug ^ "/" ^ Layout.map_file in
        book_status_is_terminal ~target ~rel:rel_json

let desk_branch_merged ~r ~target =
  if r.r_detached || r.r_ref = "" || r.r_ref = target then false
  else
    let mr = main_root () in
    let br_ref = "refs/heads/" ^ r.r_ref in
    let tgt_ref = "refs/heads/" ^ target in
    branch_exists_in mr r.r_ref
    && git_in_ok mr [ "merge-base"; "--is-ancestor"; br_ref; tgt_ref ]

let is_real_dir p =
  try (Unix.lstat p).Unix.st_kind = Unix.S_DIR with Unix.Unix_error _ -> false

(* Bottom-up empty directory prune; never follows symlinks and never deletes
   non-empty directories. Returns pruned paths in removal order. *)
let prune_empty_subtree ~dry_run ~remove_root dir =
  let rec visit is_root p acc =
    if not (is_real_dir p) then (false, acc)
    else
      let entries = try Array.to_list (Sys.readdir p) with Sys_error _ -> [ "err" ] in
      let (all_gone, acc) =
        List.fold_left (fun (all_ok, acc) name ->
          let child = Filename.concat p name in
          if is_real_dir child then
            let (gone, acc') = visit false child acc in
            (all_ok && gone, acc')
          else (false, acc)) (true, acc) entries in
      if all_gone && (not is_root || remove_root) then
        let removed =
          if dry_run then true
          else (try Unix.rmdir p; true with Unix.Unix_error _ -> false) in
        (removed, if removed then p :: acc else acc)
      else (false, acc) in
  let (_, pruned) = visit true dir [] in
  List.rev pruned

type prune_acc = {
  p_released : string list;
  p_released_paths : string list;
  p_kept : (string * string * string) list;
  p_cand_branches : string list;
}

let add_prunable_branch ~prefix b acc =
  if b <> "" && String.starts_with ~prefix b
     && not (List.mem b acc) then b :: acc
  else acc

let do_prune ~dry_run =
  let mr = main_root () in
  let target = default_target_branch () in
  let records = load_records () in
  let add_branch_pair ~pref ~primary ~ref_name detached bs =
    bs
    |> (fun acc -> if primary <> "" then add_prunable_branch ~prefix:pref primary acc else acc)
    |> (fun acc -> if not detached then add_prunable_branch ~prefix:pref ref_name acc else acc) in
  let mark_released acc r ap =
    let cands =
      match kind_of_record r with
      | "map" ->
          if map_is_terminal ~slug:r.r_quest ~target then
            let primary = if r.r_quest <> "" then Layout.map_branch r.r_quest else "" in
            add_branch_pair ~pref:(Layout.map_branch_kind ^ "/") ~primary
              ~ref_name:r.r_ref r.r_detached acc.p_cand_branches
          else acc.p_cand_branches
      | _ ->
          let primary = if r.r_quest <> "" then Layout.work_branch r.r_quest else "" in
          add_branch_pair ~pref:(Layout.work_branch_kind ^ "/") ~primary
            ~ref_name:r.r_ref r.r_detached acc.p_cand_branches in
    { acc with
      p_released = r.r_run :: acc.p_released;
      p_released_paths = ap :: acc.p_released_paths;
      p_cand_branches = cands } in
  let init = { p_released = []; p_released_paths = []; p_kept = []; p_cand_branches = [] } in
  let acc =
    List.fold_left (fun acc r ->
      let ap = abs_path r.r_path in
      if not (Sys.file_exists ap) then begin
        if not dry_run then
          (try delete_record r; ignore (prune_desk_empty_parents r.r_path)
           with Sys_error _ | Unix.Unix_error _ -> ());
        mark_released acc r ap
      end else
        match inspect_info r.r_path with
        | Error _ ->
            { acc with p_kept = (r.r_run, r.r_path, "cleanup_failed") :: acc.p_kept }
        | Ok i when i.idirty ->
            { acc with p_kept = (r.r_run, r.r_path, "dirty") :: acc.p_kept }
        | Ok _ ->
            let is_prunable =
              match kind_of_record r with
              | "map" -> map_is_terminal ~slug:r.r_quest ~target
              | _ -> quest_is_terminal ~quest:r.r_quest ~target || desk_branch_merged ~r ~target in
            if is_prunable then
              if dry_run then mark_released acc r ap
              else
                match release_record r false with
                | Ok _ -> mark_released acc r ap
                | Error _ ->
                    { acc with p_kept = (r.r_run, r.r_path, "cleanup_failed") :: acc.p_kept }
            else
              { acc with p_kept = (r.r_run, r.r_path, "active") :: acc.p_kept })
      init records in
  let prune_warnings =
    if dry_run then []
    else
      match prune_git_worktrees ~mr with
      | Some w -> [ prune_warning_to_json w ]
      | None -> [] in
  let deleted_branches =
    List.sort_uniq String.compare acc.p_cand_branches
    |> List.filter (fun br ->
         delete_merged_branch
           ~exclude_paths:(if dry_run then acc.p_released_paths else [])
           ~branch:br ~target ~dry_run ()) in
  let repo_dir = repo_desks_dir () in
  let central_pruned =
    List.concat_map (fun sub ->
      prune_empty_subtree ~dry_run ~remove_root:true (Filename.concat repo_dir sub))
      [ Layout.quests_desks_subdir; Layout.maps_desks_subdir; Layout.runs_desks_subdir; "drafts" ] in
  let legacy_bp3 = Filename.concat mr ".bp3" in
  let legacy_pruned =
    let sub_pruned =
      List.concat_map (fun sub ->
        prune_empty_subtree ~dry_run ~remove_root:true (Filename.concat legacy_bp3 sub))
        [ "worktrees"; "desks" ] in
    let root_pruned =
      if is_real_dir legacy_bp3 then
        let entries = try Array.to_list (Sys.readdir legacy_bp3) with Sys_error _ -> [ "err" ] in
        let remaining =
          List.filter (fun e ->
            let full = Filename.concat legacy_bp3 e in
            not (List.mem full sub_pruned)) entries in
        if remaining = [] then
          if dry_run then [ legacy_bp3 ]
          else if (try Unix.rmdir legacy_bp3; true with Unix.Unix_error _ -> false) then [ legacy_bp3 ]
          else []
        else []
      else [] in
    sub_pruned @ root_pruned in
  let kept_json (run_id, path, reason) =
    `Assoc [ ("run_id", json_str run_id); ("path", json_str path);
             ("reason", json_str reason) ] in
  let warn_field =
    if prune_warnings = [] then []
    else [ ("warnings", `List prune_warnings) ] in
  Ok (`Assoc ([
    ("ok", `Bool true);
    ("dry_run", `Bool dry_run);
    ("released", `List (List.map json_str (List.rev acc.p_released)));
    ("kept", `List (List.map kept_json (List.rev acc.p_kept)));
    ("deleted_branches", `List (List.map json_str deleted_branches));
    ("pruned_dirs", `List (List.map json_str (central_pruned @ legacy_pruned)));
  ] @ warn_field))

let parse_opt_base_flag ~label args =
  let rec loop base = function
    | [] -> Ok base
    | "--base" :: b :: rest ->
        if base <> None then cli_usage ("duplicate --base in worktree " ^ label)
        else loop (Some b) rest
    | [ "--base" ] -> cli_usage "--base needs a ref value"
    | other :: _ -> cli_usage ("unexpected argument in worktree " ^ label ^ ": " ^ other) in
  loop None args

let parse_map_release_flags args =
  let rec loop slug force = function
    | [] ->
        (match slug with
         | Some s -> Ok (s, force)
         | None -> cli_usage "worktree release --map needs one slug")
    | "--map" :: s :: rest ->
        if slug <> None then cli_usage "duplicate --map"
        else loop (Some s) force rest
    | [ "--map" ] -> cli_usage "--map needs one slug"
    | "--force" :: rest ->
        if force then cli_usage "duplicate --force"
        else loop slug true rest
    | other :: _ -> cli_usage ("unexpected argument in worktree release --map: " ^ other) in
  loop None false args

let run_result = function
  | "prepare" :: "--quest" :: quest :: rest ->
      let* base = parse_opt_base_flag ~label:"prepare --quest" rest in
      do_prepare_quest ?base quest
  | "prepare" :: "--quest" :: [] -> cli_usage "worktree prepare --quest needs one quest slug"
  | "prepare" :: "--map" :: slug :: rest ->
      let* base = parse_opt_base_flag ~label:"prepare --map" rest in
      do_prepare_map ?base slug
  | "prepare" :: "--map" :: [] -> cli_usage "worktree prepare --map needs one map slug"
  | "prepare" :: "--draft" :: [slug] -> do_prepare_draft slug
  | "prepare" :: "--draft" :: _ -> cli_usage "worktree prepare --draft needs one slug"
  | "release" :: "--quest" :: [quest] -> do_release_quest quest
  | "release" :: rest when List.mem "--map" rest ->
      let* (slug, force) = parse_map_release_flags rest in
      do_release_map slug force
  | "release" :: rest when List.mem "--draft" rest ->
      let* (slug, force) = parse_draft_release_flags rest in
      do_release_draft slug force
  | "land" :: rest ->
      let* (slug, target) = parse_draft_land_flags rest in
      do_land_draft slug target
  | "prepare" :: quest :: node :: rest ->
      let* (run_id, commit, path) = parse_prepare_flags rest in
      let* run_id =
        match run_id with
        | Some r -> Ok r
        | None -> cli_usage "worktree prepare needs --run <run-id>" in
      do_prepare quest node run_id commit path
  | "prepare" :: _ -> cli_usage "worktree prepare needs <quest> <node> --run <run-id>"
  | "check" :: rest ->
      let* (run_id, _) = parse_run_flag rest in
      let* run_id =
        match run_id with
        | Some r -> Ok r
        | None -> cli_usage "worktree check needs --run <run-id>" in
      do_check run_id
  | "release" :: rest ->
      let* (run_id, force) = parse_run_flag rest in
      let* run_id =
        match run_id with
        | Some r -> Ok r
        | None -> cli_usage "worktree release needs --run <run-id>" in
      do_release run_id force
  | "exit" :: rest ->
      let* force = parse_force rest in
      do_exit force
  | "list" :: rest ->
      let* (quest_filter, all_repos, _fmt) = parse_list_flags rest in
      if all_repos then do_list_all quest_filter
      else do_list quest_filter
  | v :: rest when v = Names.verb_prune ->
      let* dry_run = parse_prune_flags rest in
      do_prune ~dry_run
  | "derive" :: [quest; node; run_id] ->
      let+ p = derive_path quest node run_id in
      `Assoc [("ok", `Bool true); ("path", json_str p)]
  | "derive" :: _ -> cli_usage "worktree derive needs <quest> <node> <run-id>"
  | "create" :: path :: rest ->
      let* (branch, commit) = parse_create_flags rest in
      do_create path branch commit
  | ["create"] -> cli_usage "worktree create needs a path and --branch or --commit"
  | "inspect" :: [path] ->
      let+ info = inspect_info path in
      inspect_json info
  | "inspect" :: _ -> cli_usage "worktree inspect needs exactly one path"
  | "remove" :: path :: rest ->
      let* force = parse_force rest in
      do_remove path force
  | ["remove"] -> cli_usage "worktree remove needs a path"
  | verb :: _ -> cli_usage ("unknown worktree verb: " ^ verb)
  | [] -> cli_usage "worktree needs a verb: derive, create, inspect, remove, prepare, check, exit, release, land, list, or prune"

let run args =
  let result = match args with
    | ("create"|"remove"|"prepare"|"exit"|"release")::_ ->
        with_desk_lock (fun () -> run_result args)
    | v::rest when v = Names.verb_prune && not (List.mem "--dry-run" rest) ->
        with_desk_lock (fun () -> run_result args)
    | _ -> run_result args in
  unwrap_cli_result result

let run_list rest =
  let (quest_filter, all_repos, fmt) = unwrap_cli_result (parse_list_flags rest) in
  let v =
    unwrap_cli_result
      (if all_repos then do_list_all quest_filter else do_list quest_filter) in
  (fmt, v)
