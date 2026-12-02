(* worktree — git worktree layers for bp3.
   Util layer: derive a central worktree path under
   $BP3_DESKS_DIR (~/.bp3/desks)/<repo>-<hash8>/{quests,runs},
   create a worktree on a branch or detached at a commit,
   inspect its ref and dirty state, and remove it.
   The dirty refusal lives in the remove primitive itself,
   so no caller can forget it.
   Bookkeeping layer: a machine-local registry under
   <repo_desks_dir>/.meta/ keyed by run_id (with read+release
   fallback to legacy <main_root>/.bp3/desks/), composed into
   prepare/check/exit/release/list. Dirty and stale stay
   derived, never stored. *)
open Gitx

(* ---------- canonical repo & central desk paths ---------- *)
let canon p = try Unix.realpath p with _ -> p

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
  Layout.desks_base_of
    (Sys.getenv_opt Layout.desks_env_var)
    (Sys.getenv_opt "HOME")

let repo_desks_dir () =
  let common = match git_common_dir () with
    | Some c -> canon c
    | None -> canon (current_root ()) in
  let mr = main_root () in
  let key = Layout.repo_key (Filename.basename mr) common in
  Layout.repo_desks_dir (desks_base ()) key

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
  Store.check_slug quest;
  Store.check_slug node;
  if not (valid_run_id run_id) then usage ("invalid run id: " ^ run_id);
  Layout.run_desk_dir (repo_desks_dir ()) quest node run_id

(* ---------- git in a worktree ---------- *)
let abs_path p =
  if Filename.is_relative p then Filename.concat (main_root ()) p else p

let git_in dir args = run_capture ("git" :: "-C" :: dir :: args)
let git_in_ok dir args = run_status ("git" :: "-C" :: dir :: args) = 0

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

let worktrees_holding_branch branch =
  List.filter_map (fun (p, br) -> if br = Some branch then Some p else None)
    (worktree_branch_pairs ())

(* ---------- inspect ---------- *)
type inspection = {
  ipath : string; iref : string; idetached : bool;
  idirty : bool; ichanged : int;
}

let inspect_info path =
  let abs = abs_path path in
  if not (Sys.file_exists abs) then not_found "worktree" path;
  let top, code = git_in abs ["rev-parse"; "--show-toplevel"] in
  if code <> 0 || top = "" then
    err Names.e_not_found (`Assoc [("worktree", json_str path)])
      "Path is not a git worktree." 2;
  if canon top <> canon abs then
    err Names.e_not_found (`Assoc [("worktree", json_str path)])
      "Path is not a worktree root." 2;
  let br, bcode = git_in abs ["symbolic-ref"; "--quiet"; "--short"; "HEAD"] in
  let (ref_, detached) =
    if bcode = 0 && br <> "" then (br, false)
    else
      let sha, scode = git_in abs ["rev-parse"; "HEAD"] in
      if scode <> 0 || sha = "" then
        err Names.e_not_found (`Assoc [("worktree", json_str path)])
          "Worktree has no readable HEAD." 2;
      (sha, true) in
  let status, _ = git_in abs ["status"; "--porcelain"] in
  let lines = List.filter (fun l -> String.trim l <> "")
    (String.split_on_char '\n' status) in
  { ipath = path; iref = ref_; idetached = detached;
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

let do_create ?base path branch commit =
  (match branch, commit with
   | Some _, Some _ | None, None ->
       usage "worktree create needs exactly one of --branch or --commit"
   | _ -> ());
  let abs = abs_path path in
  if Sys.file_exists abs then
    err Names.e_exists (`Assoc [("path", json_str path)])
      "Worktree path already exists." 1;
  let resolved_base =
    match base with
    | None -> None
    | Some b ->
        (match resolve_commit b with
         | Some full -> Some full
         | None -> not_found "base ref" b) in
  let args = match branch, commit with
    | Some b, None ->
        if not (valid_branch b) then usage ("invalid branch: " ^ b);
        if List.mem b (checked_out_branches ()) then
          err Names.e_branch_checked_out (`Assoc [("branch", json_str b)])
            "Branch is already checked out in another worktree." 1;
        (match ref_tip ("refs/heads/" ^ b) with
         | Some _ -> ["worktree"; "add"; abs; b]
         | None ->
             (match resolved_base with
              | Some base_sha -> ["worktree"; "add"; "-b"; b; abs; base_sha]
              | None -> ["worktree"; "add"; "-b"; b; abs]))
    | None, Some c ->
        let full = match resolve_commit c with
          | Some f -> f | None -> not_found "commit" c in
        ["worktree"; "add"; "--detach"; abs; full]
    | _ -> usage "worktree create needs exactly one of --branch or --commit" in
  Util.mkdir_p (Filename.dirname abs);
  let rec try_add attempts_left =
    if run_status (git args) = 0 then ()
    else
      match branch with
      | Some b when List.mem b (checked_out_branches ()) ->
          err Names.e_branch_checked_out (`Assoc [("branch", json_str b)])
            "Branch is already checked out in another worktree." 1
      | _ when attempts_left > 1 ->
          Unix.sleepf 0.05;
          try_add (attempts_left - 1)
      | _ ->
          err Names.e_worktree (`Assoc [("path", json_str path)])
            "git worktree add failed; check the path and ref and retry." 1 in
  try_add 3;
  inspect_json (inspect_info path)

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
  let c_repo = canon_best (repo_desks_dir ()) in
  let c_legacy = Filename.concat (main_root ()) Layout.legacy_desks_root in
  if String.starts_with ~prefix:(c_repo ^ "/") c_abs then
    prune_empty_parents ~stop_at:c_repo path
  else if String.starts_with ~prefix:(c_legacy ^ "/") c_abs then
    prune_empty_parents ~stop_at:c_legacy path
  else []

(* ---------- remove: the dirty refusal lives here ---------- *)
let do_remove path force =
  let info = inspect_info path in
  if info.idirty && not force then
    err Names.e_dirty_tree
      (`Assoc [("path", json_str path); ("changed_count", `Int info.ichanged)])
      "Worktree is dirty; commit the work or remove with --force." 1;
  let abs = abs_path path in
  let mr = main_root () in
  if mr <> "" && mr = canon abs then
    err Names.e_main_worktree (`Assoc [("path", json_str path)])
      "Refusing to remove the main worktree." 1;
  let args = ["worktree"; "remove"] @ (if force then ["--force"] else []) @ [abs] in
  if run_status ("git" :: "-C" :: mr :: args) <> 0 then
    (let again = inspect_info path in
     if again.idirty && not force then
       err Names.e_dirty_tree
         (`Assoc [("path", json_str path); ("changed_count", `Int again.ichanged)])
         "Worktree is dirty; commit the work or remove with --force." 1
     else
       err Names.e_worktree (`Assoc [("path", json_str path)])
         "git worktree remove failed; inspect the worktree and retry." 1);
  ignore (prune_desk_empty_parents path);
  `Assoc [("ok", `Bool true); ("path", json_str path); ("removed", `Bool true)]

(* ---------- bookkeeping: one file per run_id ---------- *)
(* One record per Run, stored as one file per key at
   <repo_desks_dir>/.meta/<run_id>.json: the creation facts that
   cannot be derived (above all the actual path when --path
   overrides the derivation). Created exclusively and
   published by hard link, so parallel writers for distinct
   Run IDs never rewrite each other's records. Dirty and
   stale are never stored; they are recomputed live by
   check/list. Release deletes the file — no tombstone.
   Legacy <main_root>/.bp3/desks/<run_id>.json records are
   read-only fallback on load and unlinked on release; new
   records are never written inside the repo. *)
type record = {
  r_run : string; r_quest : string; r_node : string;
  r_path : string; r_ref : string; r_detached : bool;
  r_created : int;
}

let desks_meta_dir () = Layout.desks_meta_dir (repo_desks_dir ())
let desk_file run_id = Filename.concat (desks_meta_dir ()) (run_id ^ ".json")
let legacy_desks_dir () = Filename.concat (main_root ()) Layout.legacy_desks_meta_dir
let legacy_desk_file run_id = Filename.concat (legacy_desks_dir ()) (run_id ^ ".json")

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
    with _ -> None

let load_record run_id =
  if not (valid_run_id run_id) then None
  else
    match load_record_file (desk_file run_id) with
    | Some r -> Some r
    | None -> load_record_file (legacy_desk_file run_id)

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
    with _ -> []

let load_records () =
  let seen = Hashtbl.create 16 in
  let add_from dir =
    List.iter (fun run_id ->
      if valid_run_id run_id && not (Hashtbl.mem seen run_id) then
        match load_record_file (Filename.concat dir (run_id ^ ".json")) with
        | Some r -> Hashtbl.replace seen run_id r
        | None -> ())
      (json_run_ids_in dir) in
  add_from (desks_meta_dir ());
  add_from (legacy_desks_dir ());
  Hashtbl.fold (fun _ r acc -> r :: acc) seen []
  |> List.sort (fun a b -> String.compare a.r_run b.r_run)

(* Publish one record exclusively: write a per-process temp
   file in the same directory, then hard-link it to the
   final name. The link fails if the key already exists, so
   no writer ever clobbers another Run's record. *)
let save_record r =
  let dir = desks_meta_dir () in
  Util.mkdir_p dir;
  let final = desk_file r.r_run in
  let tmp = Filename.concat dir
      (Printf.sprintf ".%s.%d.tmp" r.r_run (Unix.getpid ())) in
  let json = `Assoc [("run_id", json_str r.r_run);
                     ("quest", json_str r.r_quest);
                     ("node", json_str r.r_node);
                     ("path", json_str r.r_path);
                     ("ref", json_str r.r_ref);
                     ("detached", `Bool r.r_detached);
                     ("created_ts", `Int r.r_created)] in
  let oc = open_out_bin tmp in
  output_string oc (Yojson.Safe.to_string json);
  close_out oc;
  try Unix.link tmp final; Unix.unlink tmp; true
  with Unix.Unix_error (Unix.EEXIST, _, _) ->
    (try Unix.unlink tmp with _ -> ()); false

let delete_record run_id =
  (try Unix.unlink (desk_file run_id) with _ -> ());
  (try Unix.unlink (legacy_desk_file run_id) with _ -> ())

let now_s () = int_of_float (Clock.time ())
let stale_s r = max 0 (now_s () - r.r_created)

let record_json r =
  [("run_id", json_str r.r_run); ("quest", json_str r.r_quest);
   ("node", json_str r.r_node); ("path", json_str r.r_path);
   ("ref", json_str r.r_ref); ("detached", `Bool r.r_detached);
   ("created_ts", `Int r.r_created)]

let live_json r =
  let base = record_json r in
  if not (Sys.file_exists (abs_path r.r_path)) then
    base @ [("missing", `Bool true); ("orphan", `Bool false)]
  else
    (try
       let i = inspect_info r.r_path in
       let base = List.filter (fun (k, _) -> k <> "ref" && k <> "detached") base in
       base @ [("ref", json_str i.iref); ("detached", `Bool i.idetached);
               ("dirty", `Bool i.idirty); ("changed_count", `Int i.ichanged);
               ("stale_s", `Int (stale_s r)); ("missing", `Bool false);
               ("orphan", `Bool false)]
     with Verdict _ ->
       base @ [("missing", `Bool true); ("orphan", `Bool false)])

let prepare_verdict r existing =
  let fields = [("ok", `Bool true)] @ record_json r in
  `Assoc (if existing then fields @ [("existing", `Bool true)] else fields)

let do_prepare quest node run_id commit path_override =
  Store.check_creatable quest;
  Store.check_creatable node;
  let default_path = derive_path quest node run_id in
  match load_record run_id with
  | Some r ->
      if Sys.file_exists (abs_path r.r_path) then prepare_verdict r true
      else begin
        (* record outlived its worktree: rebuild it in place *)
        let _ = if r.r_detached then do_create r.r_path None (Some r.r_ref)
                else do_create r.r_path (Some r.r_ref) None in
        prepare_verdict r true
      end
  | None ->
      let path = match path_override with Some p -> p | None -> default_path in
      let branch = Layout.node_branch_short quest (Store.canon_node_id node) in
      let _ = (match commit with
               | Some c -> do_create path None (Some c)
               | None -> do_create path (Some branch) None) in
      let i = inspect_info path in
      let r = { r_run = run_id; r_quest = quest; r_node = node; r_path = path;
                r_ref = i.iref; r_detached = i.idetached;
                r_created = now_s () } in
      if save_record r then prepare_verdict r false
      else (match load_record run_id with
            | Some existing -> prepare_verdict existing true
            | None -> prepare_verdict r false)

(* Node 8: one worktree per quest for a whole induct.
   Record key is quest-<quest>; node field is "(quest)". *)
let quest_run_id quest = "quest-" ^ quest
let draft_run_id slug = "draft-" ^ slug
let map_run_id slug = "map-" ^ slug

let validate_base_opt = function
  | None -> ()
  | Some b ->
      if resolve_commit b = None then not_found "base ref" b

let do_prepare_quest ?base quest =
  Store.check_creatable quest;
  validate_base_opt base;
  let run_id = quest_run_id quest in
  match load_record run_id with
  | Some r ->
      if Sys.file_exists (abs_path r.r_path) then prepare_verdict r true
      else begin
        let _ = do_create ?base r.r_path (Some r.r_ref) None in
        prepare_verdict r true
      end
  | None ->
      let path = Layout.quest_desk_dir (repo_desks_dir ()) quest in
      let branch = Layout.work_branch quest in
      let _ = do_create ?base path (Some branch) None in
      let i = inspect_info path in
      let r = { r_run = run_id; r_quest = quest; r_node = "(quest)";
                r_path = path; r_ref = i.iref; r_detached = i.idetached;
                r_created = now_s () } in
      if save_record r then prepare_verdict r false
      else (match load_record run_id with
            | Some existing -> prepare_verdict existing true
            | None -> prepare_verdict r false)

let do_prepare_map ?base slug =
  Store.check_creatable slug;
  validate_base_opt base;
  let run_id = map_run_id slug in
  match load_record run_id with
  | Some r ->
      if Sys.file_exists (abs_path r.r_path) then prepare_verdict r true
      else begin
        let _ = do_create ?base r.r_path (Some r.r_ref) None in
        prepare_verdict r true
      end
  | None ->
      let path = Layout.map_desk_dir (repo_desks_dir ()) slug in
      let branch = Layout.map_branch slug in
      let _ = do_create ?base path (Some branch) None in
      let i = inspect_info path in
      let r = { r_run = run_id; r_quest = slug; r_node = "(map)";
                r_path = path; r_ref = i.iref; r_detached = i.idetached;
                r_created = now_s () } in
      if save_record r then prepare_verdict r false
      else (match load_record run_id with
            | Some existing -> prepare_verdict existing true
            | None -> prepare_verdict r false)

let do_prepare_draft slug =
  Store.check_creatable slug;
  let run_id = draft_run_id slug in
  match load_record run_id with
  | Some r ->
      if Sys.file_exists (abs_path r.r_path) then prepare_verdict r true
      else begin
        let _ = do_create r.r_path (Some r.r_ref) None in
        prepare_verdict r true
      end
  | None ->
      let path = Layout.draft_desk_dir (repo_desks_dir ()) slug in
      let branch = Layout.draft_branch slug in
      let _ = do_create path (Some branch) None in
      let i = inspect_info path in
      let r = { r_run = run_id; r_quest = slug; r_node = "(draft)";
                r_path = path; r_ref = i.iref; r_detached = i.idetached;
                r_created = now_s () } in
      if save_record r then prepare_verdict r false
      else (match load_record run_id with
            | Some existing -> prepare_verdict existing true
            | None -> prepare_verdict r false)

let do_check run_id =
  let r = match load_record run_id with
    | Some r -> r | None -> not_found "run" run_id in
  if not (Sys.file_exists (abs_path r.r_path)) then
    err Names.e_not_found
      (`Assoc [("run_id", json_str run_id); ("path", json_str r.r_path)])
      "Recorded worktree is missing on disk." 2;
  let i = inspect_info r.r_path in
  let stored = List.filter (fun (k, _) -> k <> "ref" && k <> "detached")
    (record_json r) in
  `Assoc ([("ok", `Bool true)] @ stored @
          [("ref", json_str i.iref); ("detached", `Bool i.idetached);
           ("dirty", `Bool i.idirty); ("changed_count", `Int i.ichanged);
           ("stale_s", `Int (stale_s r))])

let release_record r force =
  if Sys.file_exists (abs_path r.r_path) then begin
    let _ = do_remove r.r_path force in
    delete_record r.r_run;
    `Assoc ([("ok", `Bool true); ("released", `Bool true);
             ("removed", `Bool true)] @ record_json r)
  end else begin
    delete_record r.r_run;
    ignore (prune_desk_empty_parents r.r_path);
    `Assoc ([("ok", `Bool true); ("released", `Bool true);
             ("removed", `Bool false); ("missing", `Bool true)]
            @ record_json r)
  end

(* Delete local [branch] via `git branch -d` (never -D) only when it exists,
   is merged into [target] (or [assume_merged] during --dry-run preview),
   and no worktree outside [exclude_paths] holds it checked out. *)
let delete_merged_branch ?(exclude_paths = []) ?(assume_merged = false)
    ~branch ~target ~dry_run () =
  let mr = main_root () in
  let br_ref = "refs/heads/" ^ branch in
  let tgt_ref = "refs/heads/" ^ target in
  let c_excl = List.map canon_best exclude_paths in
  if not (git_in_ok mr [ "rev-parse"; "--verify"; "-q"; br_ref ^ "^{commit}" ]) then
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

(* Post-release quest cleanup (clean.1): release clean or missing desks for
   [quest], preserve dirty desks with W_DESK_DIRTY_KEPT, prune stale git
   worktree registrations after missing desks, and delete the merged local
   quest/<quest> branch. Fail-safe: never aborts a completed release. *)
let cleanup_quest ~quest ~target ~source_tip ~dry_run =
  let records =
    load_records () |> List.filter (fun r -> r.r_quest = quest) in
  let released = ref [] and released_paths = ref [] in
  let kept = ref [] and warnings = ref [] in
  let saw_missing = ref false in
  let add_warn w = if not (List.mem w !warnings) then warnings := w :: !warnings in
  List.iter (fun r ->
    let ap = abs_path r.r_path in
    let state =
      if not (Sys.file_exists ap) then Release.Desk_missing
      else
        try if (inspect_info r.r_path).idirty then Release.Desk_dirty else Release.Desk_clean
        with _ -> Release.Desk_corrupt in
    match Release.classify_desk_cleanup state with
    | Release.Keep_desk { reason; warning } ->
        kept := (r.r_run, r.r_path, reason) :: !kept;
        add_warn warning
    | Release.Release_desk ->
        if state = Release.Desk_missing then begin
          saw_missing := true;
          if not dry_run then
            (try delete_record r.r_run; ignore (prune_desk_empty_parents r.r_path) with _ -> ());
          released := r.r_run :: !released;
          released_paths := ap :: !released_paths
        end else if dry_run then begin
          released := r.r_run :: !released;
          released_paths := ap :: !released_paths
        end else begin
          try
            ignore (release_record r false);
            released := r.r_run :: !released;
            released_paths := ap :: !released_paths
          with _ ->
            kept := (r.r_run, r.r_path, "cleanup_failed") :: !kept;
            add_warn "W_DESK_CLEANUP_FAILED"
        end) records;
  let mr = main_root () in
  if !saw_missing && not dry_run then
    ignore (git_in_ok mr [ "worktree"; "prune" ]);
  let br = Layout.work_branch quest in
  let assume_merged =
    dry_run
    && git_in_ok mr [ "merge-base"; "--is-ancestor"; "refs/heads/" ^ br; source_tip ] in
  let branch_deleted =
    delete_merged_branch
      ~exclude_paths:(if dry_run then !released_paths else [])
      ~assume_merged ~branch:br ~target ~dry_run () in
  (List.rev !released, List.rev !kept, branch_deleted, List.rev !warnings)

(* Post-release map cleanup (map.3): release clean or missing desk for
   map/<slug>, preserve dirty desks with W_DESK_DIRTY_KEPT, prune stale git
   worktree registrations after missing desks, and delete the merged local
   map/<slug> branch. Fail-safe: never aborts a completed release. *)
let cleanup_map ~slug ~target ~source_tip ~dry_run =
  let run_id = map_run_id slug in
  let records =
    match load_record run_id with
    | Some r -> [ r ]
    | None -> [] in
  let released = ref [] and released_paths = ref [] in
  let kept = ref [] and warnings = ref [] in
  let saw_missing = ref false in
  let add_warn w = if not (List.mem w !warnings) then warnings := w :: !warnings in
  List.iter (fun r ->
    let ap = abs_path r.r_path in
    let state =
      if not (Sys.file_exists ap) then Release.Desk_missing
      else
        try if (inspect_info r.r_path).idirty then Release.Desk_dirty else Release.Desk_clean
        with _ -> Release.Desk_corrupt in
    match Release.classify_desk_cleanup state with
    | Release.Keep_desk { reason; warning } ->
        kept := (r.r_run, r.r_path, reason) :: !kept;
        add_warn warning
    | Release.Release_desk ->
        if state = Release.Desk_missing then begin
          saw_missing := true;
          if not dry_run then
            (try delete_record r.r_run; ignore (prune_desk_empty_parents r.r_path) with _ -> ());
          released := r.r_run :: !released;
          released_paths := ap :: !released_paths
        end else if dry_run then begin
          released := r.r_run :: !released;
          released_paths := ap :: !released_paths
        end else begin
          try
            ignore (release_record r false);
            released := r.r_run :: !released;
            released_paths := ap :: !released_paths
          with _ ->
            kept := (r.r_run, r.r_path, "cleanup_failed") :: !kept;
            add_warn "W_DESK_CLEANUP_FAILED"
        end) records;
  let mr = main_root () in
  if !saw_missing && not dry_run then
    ignore (git_in_ok mr [ "worktree"; "prune" ]);
  let br = Layout.map_branch slug in
  let assume_merged =
    dry_run
    && git_in_ok mr [ "merge-base"; "--is-ancestor"; "refs/heads/" ^ br; source_tip ] in
  let branch_deleted =
    delete_merged_branch
      ~exclude_paths:(if dry_run then !released_paths else [])
      ~assume_merged ~branch:br ~target ~dry_run () in
  (List.rev !released, List.rev !kept, branch_deleted, List.rev !warnings)

let do_release_quest quest =
  Store.check_slug quest;
  let run_id = quest_run_id quest in
  let r = match load_record run_id with
    | Some r -> r | None -> not_found "quest worktree" quest in
  release_record r false

let do_release_map slug force =
  Store.check_slug slug;
  let run_id = map_run_id slug in
  let r = match load_record run_id with
    | Some r -> r | None -> not_found "map worktree" slug in
  release_record r force

let do_release_draft slug force =
  Store.check_slug slug;
  let run_id = draft_run_id slug in
  let r = match load_record run_id with
    | Some r -> r | None -> not_found "draft worktree" slug in
  release_record r force

let worktrees_with_branches () =
  let mr = main_root () in
  let out, code = git_in mr ["worktree"; "list"; "--porcelain"] in
  if code <> 0 || out = "" then []
  else
    let lines = String.split_on_char '\n' out in
    let finish cur_wt cur_br acc =
      match cur_wt with
      | Some p -> (p, cur_br) :: acc
      | None -> acc in
    let rec go cur_wt cur_br acc = function
      | [] -> List.rev (finish cur_wt cur_br acc)
      | ln :: rest ->
          let t = String.trim ln in
          if t = "" then go None None (finish cur_wt cur_br acc) rest
          else match Util.strip_prefix ~prefix:"worktree " t with
            | Some p -> go (Some p) cur_br acc rest
            | None ->
                (match Util.strip_prefix ~prefix:"branch " t with
                 | Some r ->
                     let short = match Util.strip_prefix ~prefix:"refs/heads/" r with
                       | Some b -> b | None -> r in
                     go cur_wt (Some short) acc rest
                 | None -> go cur_wt cur_br acc rest) in
    go None None [] lines

let detect_target_branch = function
  | Some b ->
      if ref_tip ("refs/heads/" ^ b) = None then not_found "branch" b
      else Some b
  | None ->
      if ref_tip "refs/heads/master" <> None then Some "master"
      else if ref_tip "refs/heads/main" <> None then Some "main"
      else None

let target_status target_opt =
  match detect_target_branch target_opt with
  | None -> (None, [], None)
  | Some target ->
      let wts =
        worktrees_with_branches ()
        |> List.filter_map (fun (p, br_opt) ->
             match br_opt with
             | Some b when b = target && Sys.file_exists p -> Some p
             | _ -> None) in
      let dirty_wt =
        List.find_opt (fun p ->
          try (inspect_info p).idirty with Verdict _ -> false) wts in
      (Some target, wts, dirty_wt)

let do_land_draft slug target_opt =
  Store.check_slug slug;
  let run_id = draft_run_id slug in
  let r = match load_record run_id with
    | Some r -> r | None -> not_found "draft worktree" slug in
  let draft_path = abs_path r.r_path in
  if not (Sys.file_exists draft_path) then
    err Names.e_not_found (`Assoc [("draft", json_str slug); ("path", json_str r.r_path)])
      "Recorded draft worktree is missing on disk." 2;
  let dinfo = inspect_info r.r_path in
  if dinfo.idirty then
    err Names.e_dirty_tree
      (`Assoc [("path", json_str r.r_path); ("changed_count", `Int dinfo.ichanged)])
      "Draft worktree is dirty; commit your draft before landing." 1;
  let branch = Layout.draft_branch slug in
  if dinfo.idetached || dinfo.iref <> branch then
    err Names.e_not_ready
      (`Assoc [("draft", json_str slug); ("expected_branch", json_str branch);
               ("actual_ref", json_str dinfo.iref)])
      ("Draft desk is on " ^ dinfo.iref ^ ", expected " ^ branch ^ ".") 1;
  let mr = main_root () in
  let rebased = ref false in
  let max_attempts = 3 in
  let rec try_cas attempt =
    let (target_res, target_wts, dirty_wt) = target_status target_opt in
    let target = match target_res with
      | Some b -> b
      | None -> not_found "branch" (Option.value target_opt ~default:"master") in
    (match dirty_wt with
     | Some dw ->
         err Names.e_dirty_tree (`Assoc [("path", json_str dw)])
           ("Target worktree is dirty (" ^ dw ^ "); commit or clean it before landing.") 1
     | None -> ());
    let target_ref = "refs/heads/" ^ target in
    let old_target = match ref_tip target_ref with
      | Some s -> s | None -> not_found "branch" target in
    let draft_ref = "refs/heads/" ^ branch in
    let draft_tip = match ref_tip draft_ref with
      | Some s -> s | None -> not_found "branch" branch in
    let ahead_s, ahead_code = git_in mr ["rev-list"; "--count"; old_target ^ ".." ^ draft_tip] in
    let ahead = if ahead_code = 0 then Option.value (int_of_string_opt (String.trim ahead_s)) ~default:0 else 0 in
    if ahead <= 0 then
      err Names.e_not_ready
        (`Assoc [("draft", json_str slug); ("target", json_str target); ("commits_ahead", `Int 0)])
        ("Draft branch " ^ branch ^ " has no commits ahead of " ^ target ^ "; commit your draft or release it.") 1;
    let draft_tip =
      if is_ancestor old_target draft_tip then draft_tip
      else begin
        if run_status ["git"; "-C"; draft_path; "rebase"; old_target] <> 0 then begin
          ignore (run_status ["git"; "-C"; draft_path; "rebase"; "--abort"]);
          invalidate_ref_caches ();
          err Names.e_merge_conflict
            (`Assoc [("draft", json_str slug); ("branch", json_str branch); ("target", json_str target)])
            ("Rebase of " ^ branch ^ " onto " ^ target ^ " conflicted (aborted cleanly); resolve conflicts in " ^ r.r_path ^ " and retry.") 1
        end;
        invalidate_ref_caches ();
        rebased := true;
        match ref_tip draft_ref with
        | Some s -> s | None -> not_found "branch" branch
      end in
    if move_ref ~branch:target_ref ~new_tip:draft_tip ~expect_tip:old_target then begin
      List.iter (fun wt ->
        ignore (run_status ["git"; "-C"; wt; "reset"; "--hard"; "--quiet"; "HEAD"])
      ) target_wts;
      (target, draft_tip, attempt)
    end else begin
      invalidate_ref_caches ();
      if attempt >= max_attempts then
        err Names.e_stale_world
          (`Assoc [("draft", json_str slug); ("target", json_str target); ("attempts", `Int attempt)])
          ("Target branch " ^ target ^ " moved concurrently across " ^ string_of_int attempt ^ " CAS attempts; retry.") 1
      else try_cas (attempt + 1)
    end in
  let (target, landed_tip, attempts) = try_cas 1 in
  ignore (do_remove r.r_path false);
  delete_record r.r_run;
  let branch_deleted =
    run_status ["git"; "-C"; mr; "update-ref"; "-d"; "refs/heads/" ^ branch; landed_tip] = 0 in
  `Assoc [("ok", `Bool true);
          ("draft", json_str slug);
          ("branch", json_str branch);
          ("target", json_str target);
          ("commit", json_str landed_tip);
          ("rebased", `Bool !rebased);
          ("attempts", `Int attempts);
          ("landed", `Bool true);
          ("released", `Bool true);
          ("branch_deleted", `Bool branch_deleted);
          ("conductor_path", json_str mr)]

let do_release run_id force =
  let r = match load_record run_id with
    | Some r -> r | None -> not_found "run" run_id in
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
      err Names.e_not_found (`Assoc [("cwd", json_str cwd)])
        "Current directory is not inside a registered worktree." 2
  | Some r ->
      let v = release_record r force in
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
    (try
       let i = inspect_info inspect_target in
       [("ref", json_str i.iref); ("detached", `Bool i.idetached);
        ("dirty", `Bool i.idirty); ("changed_count", `Int i.ichanged)]
     with Verdict _ -> [("missing", `Bool true)]) in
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
  let (t_opt, _, dirty_opt) = target_status None in
  `Assoc [("ok", `Bool true);
          ("worktrees", `List (List.map (fun r -> `Assoc (live_json r))
                                 shown_records @ orphans));
          ("target_branch", (match t_opt with Some b -> json_str b | None -> `Null));
          ("target_dirty", `Bool (dirty_opt <> None))]

(* ---------- dispatch ---------- *)
let parse_create_flags args =
  let rec loop branch commit = function
    | [] -> (branch, commit)
    | "--branch" :: v :: rest ->
        if branch <> None then usage "duplicate flag --branch";
        loop (Some v) commit rest
    | "--commit" :: v :: rest ->
        if commit <> None then usage "duplicate flag --commit";
        loop branch (Some v) rest
    | ["--branch"] | ["--commit"] -> usage "flag needs a value"
    | f :: _ -> usage ("unknown flag: " ^ f) in
  loop None None args

let parse_force args =
  let rec loop force = function
    | [] -> force
    | "--force" :: rest ->
        if force then usage "duplicate flag --force";
        loop true rest
    | f :: _ -> usage ("unknown flag: " ^ f) in
  loop false args

(* Bookkeeping verbs address worktrees by Run ID only;
   a raw path is never their primary input. --run and a
   single positional Run ID are the same handle. *)
let parse_run_flag args =
  let rec loop run force = function
    | [] -> (run, force)
    | "--run" :: v :: rest ->
        if run <> None then usage "duplicate flag --run";
        loop (Some v) force rest
    | "--force" :: rest ->
        if force then usage "duplicate flag --force";
        loop run true rest
    | ["--run"] -> usage "--run needs a value"
    | v :: rest when String.length v < 2 || v.[0] <> '-' ->
        if run <> None then usage "worktree verb takes one Run ID";
        loop (Some v) force rest
    | f :: _ -> usage ("unknown flag: " ^ f) in
  loop None false args

let parse_prepare_flags args =
  let rec loop run commit path = function
    | [] -> (run, commit, path)
    | "--run" :: v :: rest ->
        if run <> None then usage "duplicate flag --run";
        loop (Some v) commit path rest
    | "--commit" :: v :: rest ->
        if commit <> None then usage "duplicate flag --commit";
        loop run (Some v) path rest
    | "--path" :: v :: rest ->
        if path <> None then usage "duplicate flag --path";
        loop run commit (Some v) rest
    | ["--run"] | ["--commit"] | ["--path"] -> usage "flag needs a value"
    | v :: rest when String.length v < 2 || v.[0] <> '-' ->
        if run <> None then usage "worktree prepare takes one Run ID";
        loop (Some v) commit path rest
    | f :: _ -> usage ("unknown flag: " ^ f) in
  loop None None None args

let parse_quest_flag args =
  let rec loop quest = function
    | [] -> quest
    | "--quest" :: v :: rest ->
        if quest <> None then usage "duplicate flag --quest";
        loop (Some v) rest
    | ["--quest"] -> usage "--quest needs a value"
    | f :: _ -> usage ("unknown flag: " ^ f) in
  loop None args

let parse_draft_release_flags args =
  let rec loop draft force = function
    | [] ->
        (match draft with
         | Some s -> (s, force)
         | None -> usage "worktree release --draft needs a slug")
    | "--draft" :: v :: rest ->
        if draft <> None then usage "duplicate flag --draft";
        loop (Some v) force rest
    | ["--draft"] -> usage "--draft needs a value"
    | "--force" :: rest ->
        if force then usage "duplicate flag --force";
        loop draft true rest
    | f :: _ -> usage ("unknown flag: " ^ f) in
  loop None false args

let parse_draft_land_flags args =
  let rec loop draft target = function
    | [] ->
        (match draft with
         | Some s -> (s, target)
         | None -> usage "worktree land needs --draft <slug>")
    | "--draft" :: v :: rest ->
        if draft <> None then usage "duplicate flag --draft";
        loop (Some v) target rest
    | ["--draft"] -> usage "--draft needs a value"
    | "--target" :: v :: rest ->
        if target <> None then usage "duplicate flag --target";
        loop draft (Some v) rest
    | ["--target"] -> usage "--target needs a value"
    | f :: _ -> usage ("unknown flag: " ^ f) in
  loop None None args

let parse_prune_flags args =
  let rec loop dry_run = function
    | [] -> dry_run
    | "--dry-run" :: rest ->
        if dry_run then usage "duplicate flag --dry-run";
        loop true rest
    | f :: _ -> usage ("unknown flag: " ^ f) in
  loop false args

let detect_target_branch () =
  let mr = main_root () in
  if git_in_ok mr [ "rev-parse"; "--verify"; "-q"; "refs/heads/master^{commit}" ] then "master"
  else if git_in_ok mr [ "rev-parse"; "--verify"; "-q"; "refs/heads/main^{commit}" ] then "main"
  else "master"

let quest_is_terminal ~quest ~target =
  if quest = "" then false
  else
    match Store.fold_quest quest with
    | Some (_, qs, _, _, _) when qs.st = Names.st_landed || qs.st = Names.st_deleted -> true
    | _ ->
        let mr = main_root () in
        let read_at rel =
          match git_in mr [ "show"; "refs/heads/" ^ target ^ ":" ^ rel ] with
          | (out, 0) when out <> "" -> Some out
          | _ ->
              let p = Filename.concat mr rel in
              if Sys.file_exists p && not (Sys.is_directory p) then
                let s = read_file_or p "" in
                if s = "" then None else Some s
              else None in
        let rel_json = Layout.quest_dir quest ^ "/" ^ Layout.quest_json_file in
        let rel_md = Layout.quest_dir quest ^ "/" ^ Layout.quest_file in
        match Quest_spec.resolve_status
                ~quest_json_raw:(read_at rel_json)
                ~quest_md_raw:(read_at rel_md) with
        | Some s -> s = Names.st_landed || s = "canceled"
        | None -> false

let desk_branch_merged ~r ~target =
  if r.r_detached || r.r_ref = "" || r.r_ref = target then false
  else
    let mr = main_root () in
    let br_ref = "refs/heads/" ^ r.r_ref in
    let tgt_ref = "refs/heads/" ^ target in
    git_in_ok mr [ "rev-parse"; "--verify"; "-q"; br_ref ^ "^{commit}" ]
    && git_in_ok mr [ "merge-base"; "--is-ancestor"; br_ref; tgt_ref ]

let is_real_dir p =
  try (Unix.lstat p).Unix.st_kind = Unix.S_DIR with _ -> false

(* Bottom-up empty directory prune; never follows symlinks and never deletes
   non-empty directories. Returns pruned paths in removal order. *)
let prune_empty_subtree ~dry_run ~remove_root dir =
  let pruned = ref [] in
  let rec visit is_root p =
    if not (is_real_dir p) then false
    else
      let entries = try Array.to_list (Sys.readdir p) with _ -> [ "err" ] in
      let all_gone =
        List.fold_left (fun acc name ->
          let child = Filename.concat p name in
          if is_real_dir child then
            let gone = visit false child in
            acc && gone
          else false) true entries in
      if all_gone && (not is_root || remove_root) then begin
        let removed =
          if dry_run then true
          else (try Unix.rmdir p; true with Unix.Unix_error _ -> false) in
        if removed then pruned := p :: !pruned;
        removed
      end else false in
  ignore (visit true dir);
  List.rev !pruned

let do_prune ~dry_run =
  let mr = main_root () in
  let target = detect_target_branch () in
  let records = load_records () in
  let released = ref [] and released_paths = ref [] in
  let kept = ref [] and cand_branches = ref [] in
  let add_br b =
    if b <> "" && String.starts_with ~prefix:(Layout.work_branch_kind ^ "/") b
       && not (List.mem b !cand_branches) then
      cand_branches := b :: !cand_branches in
  List.iter (fun r ->
    let ap = abs_path r.r_path in
    let mark_released () =
      released := r.r_run :: !released;
      released_paths := ap :: !released_paths;
      if r.r_quest <> "" then add_br (Layout.work_branch r.r_quest);
      if not r.r_detached then add_br r.r_ref in
    if not (Sys.file_exists ap) then begin
      if not dry_run then
        (try delete_record r.r_run; ignore (prune_desk_empty_parents r.r_path) with _ -> ());
      mark_released ()
    end else begin
      let state =
        try if (inspect_info r.r_path).idirty then `Dirty else `Clean
        with _ -> `Corrupt in
      match state with
      | `Dirty -> kept := (r.r_run, r.r_path, "dirty") :: !kept
      | `Corrupt -> kept := (r.r_run, r.r_path, "cleanup_failed") :: !kept
      | `Clean ->
          if quest_is_terminal ~quest:r.r_quest ~target || desk_branch_merged ~r ~target then begin
            if dry_run then mark_released ()
            else begin
              try
                ignore (release_record r false);
                mark_released ()
              with _ ->
                kept := (r.r_run, r.r_path, "cleanup_failed") :: !kept
            end
          end else
            kept := (r.r_run, r.r_path, "active") :: !kept
    end) records;
  if not dry_run then
    ignore (git_in_ok mr [ "worktree"; "prune" ]);
  let deleted_branches =
    List.sort_uniq String.compare !cand_branches
    |> List.filter (fun br ->
         delete_merged_branch
           ~exclude_paths:(if dry_run then !released_paths else [])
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
        let entries = try Array.to_list (Sys.readdir legacy_bp3) with _ -> [ "err" ] in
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
  `Assoc [
    ("ok", `Bool true);
    ("dry_run", `Bool dry_run);
    ("released", `List (List.map json_str (List.rev !released)));
    ("kept", `List (List.map kept_json (List.rev !kept)));
    ("deleted_branches", `List (List.map json_str deleted_branches));
    ("pruned_dirs", `List (List.map json_str (central_pruned @ legacy_pruned)));
  ]

let parse_opt_base_flag ~label args =
  let rec loop base = function
    | [] -> base
    | "--base" :: b :: rest ->
        if base <> None then usage ("duplicate --base in worktree " ^ label);
        loop (Some b) rest
    | [ "--base" ] -> usage "--base needs a ref value"
    | other :: _ -> usage ("unexpected argument in worktree " ^ label ^ ": " ^ other) in
  loop None args

let parse_map_release_flags args =
  let rec loop slug force = function
    | [] ->
        (match slug with Some s -> (s, force) | None -> usage "worktree release --map needs one slug")
    | "--map" :: s :: rest ->
        if slug <> None then usage "duplicate --map";
        loop (Some s) force rest
    | [ "--map" ] -> usage "--map needs one slug"
    | "--force" :: rest ->
        if force then usage "duplicate --force";
        loop slug true rest
    | other :: _ -> usage ("unexpected argument in worktree release --map: " ^ other) in
  loop None false args

let run = function
  | "prepare" :: "--quest" :: quest :: rest ->
      let base = parse_opt_base_flag ~label:"prepare --quest" rest in
      do_prepare_quest ?base quest
  | "prepare" :: "--quest" :: [] -> usage "worktree prepare --quest needs one quest slug"
  | "prepare" :: "--map" :: slug :: rest ->
      let base = parse_opt_base_flag ~label:"prepare --map" rest in
      do_prepare_map ?base slug
  | "prepare" :: "--map" :: [] -> usage "worktree prepare --map needs one map slug"
  | "prepare" :: "--draft" :: [slug] -> do_prepare_draft slug
  | "prepare" :: "--draft" :: _ -> usage "worktree prepare --draft needs one slug"
  | "release" :: "--quest" :: [quest] -> do_release_quest quest
  | "release" :: rest when List.mem "--map" rest ->
      let (slug, force) = parse_map_release_flags rest in
      do_release_map slug force
  | "release" :: rest when List.mem "--draft" rest ->
      let (slug, force) = parse_draft_release_flags rest in
      do_release_draft slug force
  | "land" :: rest ->
      let (slug, target) = parse_draft_land_flags rest in
      do_land_draft slug target
  | "prepare" :: quest :: node :: rest ->
      let (run_id, commit, path) = parse_prepare_flags rest in
      let run_id = (match run_id with
        | Some r -> r | None -> usage "worktree prepare needs --run <run-id>") in
      do_prepare quest node run_id commit path
  | "prepare" :: _ -> usage "worktree prepare needs <quest> <node> --run <run-id>"
  | "check" :: rest ->
      let (run_id, _) = parse_run_flag rest in
      let run_id = (match run_id with
        | Some r -> r | None -> usage "worktree check needs --run <run-id>") in
      do_check run_id
  | "release" :: rest ->
      let (run_id, force) = parse_run_flag rest in
      let run_id = (match run_id with
        | Some r -> r | None -> usage "worktree release needs --run <run-id>") in
      do_release run_id force
  | "exit" :: rest -> do_exit (parse_force rest)
  | "list" :: rest -> do_list (parse_quest_flag rest)
  | v :: rest when v = Names.verb_prune -> do_prune ~dry_run:(parse_prune_flags rest)
  | "derive" :: [quest; node; run_id] ->
      `Assoc [("ok", `Bool true); ("path", json_str (derive_path quest node run_id))]
  | "derive" :: _ -> usage "worktree derive needs <quest> <node> <run-id>"
  | "create" :: path :: rest ->
      let (branch, commit) = parse_create_flags rest in
      do_create path branch commit
  | ["create"] -> usage "worktree create needs a path and --branch or --commit"
  | "inspect" :: [path] -> inspect_json (inspect_info path)
  | "inspect" :: _ -> usage "worktree inspect needs exactly one path"
  | "remove" :: path :: rest -> do_remove path (parse_force rest)
  | ["remove"] -> usage "worktree remove needs a path"
  | verb :: _ -> usage ("unknown worktree verb: " ^ verb)
  | [] -> usage "worktree needs a verb: derive, create, inspect, remove, prepare, check, exit, release, land, list, or prune"
