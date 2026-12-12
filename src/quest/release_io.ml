(* release_io — git/gh I/O door for top-level `bp3 release`:
   - `bp3 release <quest> [flags]`       promote & release a goal_fin quest
   - `bp3 release --commit <sha> [flags]` cut a bugfix release from a commit
   - `bp3 release (<quest> | --tag <v>) --publish-only`  recover GitHub publish
   All pure version/URL/quest-meta/notes logic lives in Release. *)
open Gitx
open Store
open Syntax.Result_syntax

type opts = {
  quest : string option;
  map : string option;
  commit : string option;
  bump : string option;
  target : string option;
  remote : string;
  reason : string option;
  tag : string option;
  no_gh : bool;
  no_install : bool;
  ff_only : bool;
  dry_run : bool;
  publish_only : bool;
  fmt : string;
  help : bool;
}

let help_release =
  "bp3 release - atomic CAS quest/map promotion and semver release (GitHub Release or annotated git tag):\n\
  \  bp3 release <quest> [--bump major|minor|patch|none] [--target <branch>] [--remote <name>] [--reason <text>] [--ff-only] [--no-gh] [--no-deploy] [--dry-run] [--format json|table]\n\
  \  bp3 release --map <slug> [--bump major|minor|patch|none] [--target <branch>] [--remote <name>] [--reason <text>] [--ff-only] [--no-gh] [--no-deploy] [--dry-run] [--format json|table]\n\
  \  bp3 release --commit <sha> [--bump patch|minor|major] [--target <branch>] [--remote <name>] [--reason <text>] [--ff-only] [--no-gh] [--no-deploy] [--dry-run] [--format json|table]\n\
  \  bp3 release (<quest> | --tag <vX.Y.Z>) --publish-only [--target <branch>] [--remote <name>] [--format json|table]\n\
  Requires BP3_DECIDER=human for any real release (--dry-run is read-only). --no-install is an alias for --no-deploy.\n\
  Example: BP3_DECIDER=human bp3 release 2026-11-23-quest-promote-release\n"

let parse_args args : (opts, cli_err) result =
  let init = {
    quest = None; map = None; commit = None; bump = None; target = None;
    remote = "origin"; reason = None; tag = None;
    no_gh = false; no_install = false; ff_only = false;
    dry_run = false; publish_only = false;
    fmt = "json"; help = false;
  } in
  let rec loop seen_remote seen_fmt acc = function
    | [] -> Ok acc
    | ("-h" | "--help") :: _ -> Ok { acc with help = true }
    | "--map" :: v :: rest ->
        if acc.map <> None then cli_usage "duplicate flag --map"
        else loop seen_remote seen_fmt { acc with map = Some v } rest
    | "--commit" :: v :: rest ->
        if acc.commit <> None then cli_usage "duplicate flag --commit"
        else loop seen_remote seen_fmt { acc with commit = Some v } rest
    | "--bump" :: v :: rest ->
        if acc.bump <> None then cli_usage "duplicate flag --bump"
        else loop seen_remote seen_fmt { acc with bump = Some v } rest
    | "--target" :: v :: rest ->
        if acc.target <> None then cli_usage "duplicate flag --target"
        else loop seen_remote seen_fmt { acc with target = Some v } rest
    | "--remote" :: v :: rest ->
        if seen_remote then cli_usage "duplicate flag --remote"
        else loop true seen_fmt { acc with remote = v } rest
    | "--reason" :: v :: rest ->
        if acc.reason <> None then cli_usage "duplicate flag --reason"
        else loop seen_remote seen_fmt { acc with reason = Some v } rest
    | "--tag" :: v :: rest ->
        if acc.tag <> None then cli_usage "duplicate flag --tag"
        else loop seen_remote seen_fmt { acc with tag = Some v } rest
    | "--format" :: v :: rest ->
        if seen_fmt then cli_usage "duplicate flag --format"
        else if v <> "json" && v <> "table" then cli_usage "--format must be json or table"
        else loop seen_remote true { acc with fmt = v } rest
    | "--no-gh" :: rest ->
        if acc.no_gh then cli_usage "duplicate flag --no-gh"
        else loop seen_remote seen_fmt { acc with no_gh = true } rest
    | ("--no-deploy" | "--no-install") :: rest ->
        if acc.no_install then cli_usage "cannot duplicate or combine --no-deploy and --no-install"
        else loop seen_remote seen_fmt { acc with no_install = true } rest
    | "--ff-only" :: rest ->
        if acc.ff_only then cli_usage "duplicate flag --ff-only"
        else loop seen_remote seen_fmt { acc with ff_only = true } rest
    | "--dry-run" :: rest ->
        if acc.dry_run then cli_usage "duplicate flag --dry-run"
        else loop seen_remote seen_fmt { acc with dry_run = true } rest
    | "--publish-only" :: rest ->
        if acc.publish_only then cli_usage "duplicate flag --publish-only"
        else loop seen_remote seen_fmt { acc with publish_only = true } rest
    | ("--map" | "--commit" | "--bump" | "--target" | "--remote" | "--reason" | "--tag" | "--format") :: [] ->
        cli_usage "flag needs a value"
    | f :: _ when String.length f >= 1 && f.[0] = '-' ->
        cli_usage ("unknown flag: " ^ f)
    | pos :: rest ->
        if acc.quest <> None then cli_usage ("unexpected extra positional: " ^ pos)
        else loop seen_remote seen_fmt { acc with quest = Some pos } rest in
  loop false false init args

(* Capture both stdout and stderr without going through a shell. *)
let run_capture_both ?(env = []) ?input args =
  let out_r, out_w = Unix.pipe ~cloexec:true () in
  let err_r, err_w = Unix.pipe ~cloexec:true () in
  let in_r, in_w = match input with
    | Some _ -> let r, w = Unix.pipe ~cloexec:true () in (r, Some w)
    | None -> (Unix.openfile "/dev/null" [Unix.O_RDONLY; Unix.O_CLOEXEC] 0, None) in
  let pid =
    try Some (Unix.create_process_env (List.hd args) (Array.of_list args)
                (child_env env) in_r out_w err_w)
    with Unix.Unix_error _ -> None in
  Unix.close in_r; Unix.close out_w; Unix.close err_w;
  (match in_w, input, pid with
   | Some w, Some s, Some _ ->
       let prev = Sys.signal Sys.sigpipe Sys.Signal_ignore in
       let oc = Unix.out_channel_of_descr w in
       (try output_string oc s; flush oc with Sys_error _ -> ());
       close_out_noerr oc;
       Sys.set_signal Sys.sigpipe prev
   | Some w, _, _ -> Unix.close w
   | None, _, _ -> ());
  let ic_out = Unix.in_channel_of_descr out_r in
  let out = In_channel.input_all ic_out in
  close_in ic_out;
  let ic_err = Unix.in_channel_of_descr err_r in
  let err_s = In_channel.input_all ic_err in
  close_in ic_err;
  let rec wait p =
    try snd (Unix.waitpid [] p) with Unix.Unix_error (Unix.EINTR, _, _) -> wait p in
  let code = match pid with
    | None -> 127
    | Some p -> (match wait p with Unix.WEXITED n -> n | _ -> 255) in
  (String.trim out, String.trim err_s, code)

(* Merge stderr into stdout via a single pipe so verbose verification commands
   (>64 KB stderr) can never deadlock waiting on an unread pipe buffer. *)
let run_capture_merged ?(env = []) args =
  run_capture ~env ~merge_stderr:true args

let opt_json = function Some s -> json_str s | None -> `Null

(* Default self-mode tag-gated local $PREFIX install (sync.1).
   Runs only on tagged releases in self mode (never on untagged commits),
   building/installing from install_root (the synced target worktree when
   checked out, else root) so bp3 release works from either master or a desk. *)
let default_self_install ~install_root ~tag ~version ~commit : (string option, cli_err) result =
  let prefix =
    match Sys.getenv_opt "PREFIX" with
    | Some p when p <> "" -> p
    | _ ->
        let home = match Sys.getenv_opt "HOME" with Some h -> h | None -> "." in
        Filename.concat home ".local" in
  let install_script = Filename.concat install_root "scripts/install-bp3.sh" in
  let env = [ "PREFIX=" ^ prefix ] in
  let fail detail =
    cli_error Names.e_install_failed
      (`Assoc [ ("tag", json_str tag); ("version", json_str version);
                ("commit", json_str commit); ("prefix", json_str prefix);
                ("local_tagged", `Bool true); ("detail", json_str detail) ])
      "Local release tag succeeded, but local install to PREFIX failed; run make release && make install." 1 in
  match Sys.getenv_opt "BP3_RELEASE_ARTIFACT" with
  | Some art when art <> "" ->
      let out, err_s, code = run_capture_both ~env [ install_script; art ] in
      if code <> 0 then fail (if err_s <> "" then err_s else out)
      else Ok (Some prefix)
  | _ ->
      let mout, merr, mcode = run_capture_both ~env [ "make"; "-C"; install_root; "release" ] in
      if mcode <> 0 then fail (if merr <> "" then merr else mout)
      else
        let iout, ierr, icode = run_capture_both ~env [ install_script ] in
        if icode <> 0 then fail (if ierr <> "" then ierr else iout)
        else Ok (Some prefix)

let self_install_hook :
    (install_root:string -> tag:string -> version:string -> commit:string -> (string option, cli_err) result) ref =
  ref default_self_install

type post_deploy_summary = {
  pd_status : string; (* "ok" | "failed" | "skipped" *)
  pd_deployments : Yojson.Safe.t list;
  pd_retry_commands : string list;
  pd_detail : string option;
}

type release_deploy_fn =
  install_root:string -> tag:string -> commit:string -> decider:string ->
  (post_deploy_summary, cli_err) result

let skipped_deploy_summary = {
  pd_status = "skipped";
  pd_deployments = [];
  pd_retry_commands = [];
  pd_detail = None;
}

let run_post_tag_deploy ?on_release_deploy ~(opts : opts) ~target_wts ~tag_opt ~next_ver ~new_tip ~decider ()
  : (string option * post_deploy_summary, cli_err) result =
  let env_skip =
    Sys.getenv_opt "BP3_RELEASE_NO_DEPLOY" = Some "1"
    || Sys.getenv_opt "BP3_RELEASE_NO_INSTALL" = Some "1" in
  let skip = opts.no_install || env_skip in
  let install_root = match target_wts with wt :: _ -> wt | [] -> current_root () in
  match repo_mode (), tag_opt, next_ver with
  | "self", Some t, Some nv when not skip ->
      let+ pref = !self_install_hook ~install_root ~tag:t ~version:nv ~commit:new_tip in
      (pref, { skipped_deploy_summary with pd_status = "ok" })
  | _, Some t, Some _ when not skip ->
      (match on_release_deploy with
       | Some f ->
           let+ summary = f ~install_root ~tag:t ~commit:new_tip ~decider in
           (None, summary)
       | None -> Ok (None, skipped_deploy_summary))
  | _ -> Ok (None, skipped_deploy_summary)

let deploy_failure_verdict ~tag_opt ~commit ~released_desks ~kept_desks ~branch_deleted ~pd =
  let kept_desk_json (run_id, path, reason) =
    `Assoc [ ("run_id", json_str run_id); ("path", json_str path); ("reason", json_str reason) ] in
  let retry_list = `List (List.map json_str pd.pd_retry_commands) in
  let deps_list = `List pd.pd_deployments in
  let released_list = `List (List.map json_str released_desks) in
  let guidance =
    let detail_part =
      match pd.pd_detail with
      | Some d when d <> "" -> d ^ ". "
      | _ -> "" in
    let retry_part =
      match pd.pd_retry_commands with
      | [] -> "Re-run `bp3 registry up` manually."
      | cmds -> "Retry with: " ^ String.concat " && " cmds in
    "Local git release tag succeeded, but post-tag deploy failed: " ^ detail_part ^ retry_part in
  `Assoc [
    ("ok", `Bool false);
    ("local_tagged", `Bool true);
    ("tag", opt_json tag_opt);
    ("commit", json_str commit);
    ("deploy_status", json_str "failed");
    ("deployments", deps_list);
    ("retry_commands", retry_list);
    ("released_desks", released_list);
    ("kept_desks", `List (List.map kept_desk_json kept_desks));
    ("branch_deleted", `Bool branch_deleted);
    ("error", `Assoc [
      ("code", json_str Names.e_deploy_failed);
      ("facts", `Assoc [
        ("tag", opt_json tag_opt);
        ("commit", json_str commit);
        ("local_tagged", `Bool true);
        ("deploy_status", json_str "failed");
        ("deployments", deps_list);
        ("retry_commands", retry_list);
        ("released_desks", released_list);
      ]);
      ("guidance", json_str guidance);
    ]);
  ]

let list_v_tags () =
  let out, code = git_out [ "tag"; "-l"; "v*" ] in
  if code <> 0 || out = "" then []
  else String.split_on_char '\n' out |> List.map String.trim |> List.filter (fun s -> s <> "")

let detect_target_branch = function
  | Some b ->
      if ref_tip ("refs/heads/" ^ b) = None then cli_not_found "branch" b else Ok b
  | None ->
      if ref_tip "refs/heads/master" <> None then Ok "master"
      else if ref_tip "refs/heads/main" <> None then Ok "main"
      else cli_not_found "branch" "master"

let worktrees_on_branch branch_ref =
  let out, code = git_out [ "worktree"; "list"; "--porcelain" ] in
  if code <> 0 || out = "" then []
  else
    let lines = String.split_on_char '\n' out in
    let rec go cur_wt cur_br acc = function
      | [] ->
          (match cur_wt, cur_br with
           | Some p, Some b when b = branch_ref -> List.rev (p :: acc)
           | _ -> List.rev acc)
      | ln :: rest ->
          let t = String.trim ln in
          if t = "" then
            let acc = match cur_wt, cur_br with
              | Some p, Some b when b = branch_ref -> p :: acc | _ -> acc in
            go None None acc rest
          else if String.length t > 9 && String.sub t 0 9 = "worktree " then
            go (Some (String.sub t 9 (String.length t - 9))) cur_br acc rest
          else if String.length t > 7 && String.sub t 0 7 = "branch " then
            go cur_wt (Some (String.sub t 7 (String.length t - 7))) acc rest
          else go cur_wt cur_br acc rest in
    go None None [] lines

let check_clean_dir dir =
  let out, code = run_capture [ "git"; "-C"; dir; "status"; "--porcelain" ] in
  if code <> 0 || String.trim out <> "" then
    cli_error Names.e_dirty_tree (`Assoc [ ("path", json_str dir) ])
      ("Worktree is dirty (" ^ dir ^ "); commit or clean it before releasing.") 1
  else Ok ()

let quest_promoted_info text =
  String.split_on_char '\n' text
  |> List.fold_left (fun acc ln ->
       let ln = String.trim ln in
       if ln = "" then acc
       else
         try
           let j = Yojson.Safe.from_string ln in
           if Util.get_str j "edge" "" = "promote" then
             Some (get_opt j "tag", get_opt j "commit", get_opt j "target")
           else acc
         with Yojson.Json_error _ | Yojson.Safe.Util.Type_error _ -> acc)
       None

let remote_url remote =
  let out, code = git_out [ "remote"; "get-url"; remote ] in
  if code = 0 && out <> "" then
    match Release.parse_github_repo out with
    | Some _ -> Some out
    | None ->
        let raw, rcode = git_out [ "config"; "--get"; "remote." ^ remote ^ ".url" ] in
        if rcode = 0 && raw <> "" then Some raw else Some out
  else None

let commit_subject sha =
  let out, code = git_out [ "show"; "-s"; "--format=%s"; sha ] in
  if code = 0 then out else ""

let commit_body sha =
  let out, code = git_out [ "show"; "-s"; "--format=%b"; sha ] in
  if code = 0 then out else ""

let commits_since prev_tag source_tip =
  let range = match prev_tag with
    | Some t -> t ^ ".." ^ source_tip
    | None -> source_tip in
  let out, code = git_out [ "log"; "--no-merges"; "-n"; "30"; "--format=%s (%h)"; range ] in
  if code <> 0 || out = "" then []
  else String.split_on_char '\n' out |> List.map String.trim |> List.filter (fun s -> s <> "")

let plumbing_commit ~base_tree ~parents ~files ~msg =
  !Gitx.write_guard ();
  let idx = tmp_path "rel-index" in
  let env = [ "GIT_INDEX_FILE=" ^ idx ] in
  let cleanup () = try Unix.unlink idx with Unix.Unix_error _ -> () in
  let fail detail =
    cli_error Names.e_stale_world (`Assoc [ ("detail", json_str detail) ])
      "Failed to assemble release commit in plumbing." 1 in
  Fun.protect ~finally:cleanup (fun () ->
    let* () =
      if run_status ~env (git [ "read-tree"; base_tree ]) = 0 then Ok ()
      else fail "read-tree" in
    let* () =
      result_iter (fun (path, content) ->
        let blob, code = git_out ~input:content [ "hash-object"; "-w"; "--stdin" ] in
        if code <> 0 || blob = "" then fail ("hash-object " ^ path)
        else if run_status ~env (git [ "update-index"; "--add"; "--cacheinfo";
                                       "100644," ^ blob ^ "," ^ path ]) <> 0 then
          fail ("update-index " ^ path)
        else Ok ()) files in
    let tree, code = git_out ~env [ "write-tree" ] in
    let* () = if code = 0 && tree <> "" then Ok () else fail "write-tree" in
    let parent_args = List.concat_map (fun p -> [ "-p"; p ]) parents in
    let new_tip, code = git_out ~input:msg ("commit-tree" :: tree :: parent_args) in
    if code = 0 && new_tip <> "" then Ok new_tip else fail "commit-tree")

let git_merge_tree ~ours ~theirs =
  let out, err_s, code =
    run_capture_both
      (git [ "merge-tree"; "--write-tree"; "--name-only"; "--no-messages"; ours; theirs ]) in
  let lines =
    String.split_on_char '\n' out
    |> List.map String.trim
    |> List.filter (fun s -> s <> "") in
  match code, lines with
  | 0, tree :: _ -> Ok tree
  | 1, _ :: conflicts ->
      let uniq = List.sort_uniq String.compare conflicts in
      Error (`Conflict uniq)
  | _ ->
      let detail = if err_s <> "" then err_s else out in
      Error (`Git_error detail)

let git_drifted_files ~source_tip ~target_tip =
  let mb, mb_code = git_out [ "merge-base"; target_tip; source_tip ] in
  if mb_code <> 0 || mb = "" then Error ()
  else
    let out, dcode = git_out [ "diff"; "--name-only"; mb ^ ".." ^ target_tip ] in
    if dcode <> 0 then Error ()
    else if out = "" then Ok []
    else
      Ok (String.split_on_char '\n' out
          |> List.map String.trim
          |> List.filter (fun s -> s <> ""))

let verify_merged_tree ~merged_tree ~parents ~drift ~attempt =
  let mk_opt = git_show merged_tree "Makefile" in
  let (label, cmd_opt) =
    match drift with
    | Release.None_drift -> ("none", None)
    | Release.Doc_only ->
        (match mk_opt with
         | Some mk when Release.makefile_has_target ~target:"lint" mk ->
             ("lint", Some (`Make "lint"))
         | _ -> ("skipped_no_gate", None))
    | Release.Code ->
        (match Sys.getenv_opt "BP3_RELEASE_VERIFY_CMD" with
         | Some c when String.trim c <> "" -> ("custom", Some (`Shell c))
         | _ ->
             (match mk_opt with
              | Some mk when Release.makefile_has_target ~target:"check-full" mk ->
                  ("full", Some (`Make "check-full"))
              | _ -> ("skipped_no_gate", None))) in
  let verify_err detail guidance =
    cli_error Names.e_verify_failed
      (`Assoc [ ("drift_kind", json_str (Release.drift_kind_to_string drift));
                ("verify_mode", json_str label);
                ("detail", json_str detail) ])
      guidance 1 in
  match cmd_opt with
  | None -> Ok label
  | Some spec ->
      let parent_args = List.concat_map (fun p -> [ "-p"; p ]) parents in
      let tmp_commit, ccode =
        git_out ~input:"bp3: ephemeral release verify" ("commit-tree" :: merged_tree :: parent_args) in
      let* () =
        if ccode = 0 && tmp_commit <> "" then Ok ()
        else verify_err "failed to create ephemeral verification commit"
               "Merged tree verification setup failed; target branch untouched." in
      let mr = Worktree.main_root () in
      let ephem =
        Layout.run_desk_dir (Worktree.repo_desks_dir ())
          "_release-verify" "merge"
          (Printf.sprintf "p%d-a%d" (Unix.getpid ()) attempt) in
      Util.mkdir_p (Filename.dirname ephem);
      let _wout, werr, wcode =
        run_capture_both [ "git"; "-C"; mr; "worktree"; "add"; "--detach"; ephem; tmp_commit ] in
      let* () =
        if wcode = 0 then Ok ()
        else verify_err werr "Failed to check out ephemeral verification worktree; target branch untouched." in
      let cleanup () =
        ignore (run_status [ "git"; "-C"; mr; "worktree"; "remove"; "--force"; ephem ]) in
      Fun.protect ~finally:cleanup (fun () ->
        let argv = match spec with
          | `Make tgt -> [ "make"; "-C"; ephem; tgt ]
          | `Shell c -> [ "sh"; "-c"; "cd \"$1\" && sh -c \"$2\""; "_"; ephem; c ] in
        let out, code = run_capture_merged ~env:[ "BP3_ROOT=" ^ ephem ] argv in
        if code <> 0 then
          verify_err out "Merged tree failed verification gate; target branch untouched."
        else Ok label)

let plumbing_mktag ~commit ~tag ~message =
  let name =
    let s, c = git_out [ "config"; "user.name" ] in
    if c = 0 && s <> "" then s else "bp3" in
  let email =
    let s, c = git_out [ "config"; "user.email" ] in
    if c = 0 && s <> "" then s else "bp3@local" in
  let epoch = int_of_float (Clock.time ()) in
  let payload =
    Printf.sprintf "object %s\ntype commit\ntag %s\ntagger %s <%s> %d +0000\n\n%s"
      commit tag name email epoch message in
  let out, err_s, code = run_capture_both ~input:payload (git [ "mktag" ]) in
  if code <> 0 || out = "" then
    cli_error Names.e_stale_world (`Assoc [ ("tag", json_str tag); ("detail", json_str err_s) ])
      "Failed to create annotated tag object via git mktag." 1
  else Ok out

let try_atomic_cas_update ~target ~new_tip ~old_target_tip ~tag_opt ~tag_obj_opt =
  !Gitx.write_guard ();
  let buf = Buffer.create 256 in
  Buffer.add_string buf "start\n";
  Printf.bprintf buf "update refs/heads/%s %s %s\n" target new_tip old_target_tip;
  (match tag_opt, tag_obj_opt with
   | Some t, Some obj -> Printf.bprintf buf "create refs/tags/%s %s\n" t obj
   | _ -> ());
  Buffer.add_string buf "commit\n";
  let _out, err_s, code =
    run_capture_both ~input:(Buffer.contents buf) (git [ "update-ref"; "--stdin" ]) in
  invalidate_ref_caches ();
  if code = 0 then Ok () else Error err_s

let sync_clean_worktrees wts =
  List.iter (fun wt ->
    ignore (run_status [ "git"; "-C"; wt; "reset"; "--hard"; "--quiet"; "HEAD" ])
  ) wts

let append_quest_promote_line ~quest ~from_st ~commit ~tag ~bump_str ~target
    ~release_kind ~reason ~id =
  let event =
    Store.mk_event ~edge:"promote" ~from:from_st ~to_:"landed" ~cycle:1
      ~commit:(Some commit) ~verdict:None ~reason ~id
      ~extra:[ ("tag", opt_json tag);
               ("bump", json_str bump_str);
               ("target", json_str target);
               ("release_kind", json_str release_kind) ] () in
  let+ _ =
    Store.promote_quest_r ~slug:quest ~landed_at:event.Store_db.ne_ts
      ?release_tag:tag ~event () in
  ()

let push_and_create_gh_release ~remote ~target ~tag ~repo ~title ~body ~commit =
  let _pout, perr, pcode =
    run_capture_both (git [ "push"; remote; "refs/heads/" ^ target; "refs/tags/" ^ tag ]) in
  let* () =
    if pcode = 0 then Ok ()
    else
      cli_error Names.e_remote_rejected
        (`Assoc [ ("remote", json_str remote); ("target", json_str target);
                  ("tag", json_str tag); ("commit", json_str commit);
                  ("local_tagged", `Bool true); ("detail", json_str perr) ])
        "Local tag succeeded, but non-force git push was rejected. Reconcile remote and re-run with --publish-only." 1 in
  let* () =
    if run_status [ "gh"; "release"; "view"; tag; "--repo"; repo ] <> 0 then Ok ()
    else
      cli_error Names.e_release_exists
        (`Assoc [ ("tag", json_str tag); ("repo", json_str repo);
                  ("local_tagged", `Bool true) ])
        ("GitHub Release " ^ tag ^ " already exists on " ^ repo ^ "; refusing to overwrite.") 1 in
  let gout, gerr, gcode =
    run_capture_both [ "gh"; "release"; "create"; tag; "--repo"; repo;
                       "--title"; title; "--notes"; body ] in
  if gcode <> 0 then
    cli_error Names.e_gh_failed
      (`Assoc [ ("tag", json_str tag); ("repo", json_str repo);
                ("commit", json_str commit); ("local_tagged", `Bool true);
                ("detail", json_str (if gerr <> "" then gerr else gout)) ])
      "Local tag succeeded, but gh release create failed. Fix gh auth/network and re-run with --publish-only." 1
  else Ok (if gout <> "" then Some gout else None)

let title_from_tag_body tag body =
  let lines = String.split_on_char '\n' body in
  let rec go = function
    | [] -> tag
    | l :: rest ->
        let t = String.trim l in
        if String.length t >= 2 && t.[0] = '#' && t.[1] = ' ' then
          String.trim (String.sub t 2 (String.length t - 2))
        else if t <> "" then t
        else go rest in
  go lines

let format_table_verdict v =
  match v with
  | `Assoc fs ->
      let get k = match List.assoc_opt k fs with
        | Some (`String s) -> s
        | Some (`Bool b) -> string_of_bool b
        | Some `Null | None -> "-"
        | Some other -> Yojson.Safe.to_string other in
      let base_keys =
        if get "mode" = "map" then
          [ "mode"; "map"; "map_status"; "promoted_quests";
            "lifecycle"; "lifecycle_source";
            "target"; "strategy"; "drift_kind";
            "verified_merged"; "attempts"; "declared_bump"; "bump"; "previous_tag"; "tag";
            "commit"; "release_kind"; "repo"; "release_url";
            "installed_prefix"; "deploy_status"; "released_desks"; "kept_desks";
            "branch_deleted"; "dry_run" ]
        else
          [ "mode"; "quest"; "lifecycle"; "lifecycle_source";
            "target"; "strategy"; "drift_kind";
            "verified_merged"; "attempts"; "declared_bump"; "bump"; "previous_tag"; "tag";
            "commit"; "release_kind"; "repo"; "release_url";
            "installed_prefix"; "deploy_status"; "released_desks"; "kept_desks";
            "branch_deleted"; "dry_run" ] in
      List.iter (fun k -> Printf.printf "%-18s %s\n" k (get k)) base_keys;
      (match List.assoc_opt "closed_tickets" fs with
       | Some (`List cs) when cs <> [] ->
           let ids = List.map (function
             | `Int i -> "#" ^ string_of_int i
             | other -> Yojson.Safe.to_string other) cs in
           Printf.printf "%-18s %s\n" "closed_tickets" (String.concat ", " ids)
       | _ -> ());
      (match List.assoc_opt "skipped_tickets" fs with
       | Some (`List ss) when ss <> [] ->
           let render_s = function
             | `Assoc sfs ->
                 let id_s = match List.assoc_opt "id" sfs with
                   | Some (`Int i) -> "#" ^ string_of_int i | _ -> "?" in
                 let r_s = match List.assoc_opt "reason" sfs with
                   | Some (`String r) -> r | _ -> "?" in
                 Printf.sprintf "%s (%s)" id_s r_s
             | other -> Yojson.Safe.to_string other in
           Printf.printf "%-18s %s\n" "skipped_tickets"
             (String.concat ", " (List.map render_s ss))
       | _ -> ());
      (match List.assoc_opt "warnings" fs with
       | Some (`List ws) when ws <> [] ->
           let render_w = function
             | `String s -> s
             | `Assoc wfs -> (
                 let detail =
                   match List.assoc_opt "message" wfs with
                   | Some (`String m) when m <> "" -> Some m
                   | _ -> (
                       match List.assoc_opt "reason" wfs with
                       | Some (`String r) when r <> "" -> Some r
                       | _ -> None) in
                 match List.assoc_opt "code" wfs, detail with
                 | Some (`String c), Some d -> Printf.sprintf "%s (%s)" c d
                 | Some (`String c), None -> c
                 | _ -> Yojson.Safe.to_string (`Assoc wfs))
             | other -> Yojson.Safe.to_string other in
           Printf.printf "%-18s %s\n" "warnings"
             (String.concat "; " (List.map render_w ws))
       | _ -> ());
      (match List.assoc_opt "notes" fs with
       | Some (`String n) when n <> "" ->
           Printf.printf "\n%s" n;
           if n.[String.length n - 1] <> '\n' then print_newline ()
       | _ -> ())
  | other -> print_endline (Yojson.Safe.to_string other)

let emit_verdict ~fmt v =
  if fmt = "table" then format_table_verdict v
  else Render.print_verdict ~fmt:"json" v

let load_manifest () =
  match Backpack.load_opt (current_root ()) with
  | Ok opt -> Ok opt
  | Error detail ->
      cli_error Names.e_invalid_config
        (`Assoc [("file", json_str Layout.manifest_file); ("detail", json_str detail)])
        ("Invalid " ^ Layout.manifest_file ^ ": " ^ detail) 1

let first_some a b = match a with Some _ -> a | None -> b

let ticket_close_reason ~label ~tag_opt ~commit =
  let ref_s = match tag_opt with Some t -> t | None -> Release.short_sha commit in
  Printf.sprintf "Landed %s (%s)" label ref_s

let close_tickets_fields ~dry_run ~reason ~ids =
  try
    let res = Ticket_store.auto_close_many ~dry_run ~ids ~reason () in
    let closed = `List (List.map (fun id -> `Int id) res.Ticket_store.ac_closed) in
    let skipped =
      `List (List.map (fun (id, r) ->
        `Assoc [ ("id", `Int id); ("reason", json_str r) ]) res.Ticket_store.ac_skipped) in
    ([ ("closed_tickets", closed); ("skipped_tickets", skipped) ], [])
  with Db.Error (_, v) ->
    let msg =
      match v with
      | `Assoc fs -> (
          match List.assoc_opt "error" fs with
          | Some (`Assoc efs) -> (
              match List.assoc_opt "guidance" efs with
              | Some (`String g) when g <> "" -> g
              | _ -> Yojson.Safe.to_string v)
          | _ -> Yojson.Safe.to_string v)
      | _ -> Yojson.Safe.to_string v in
    let warn =
      `Assoc [ ("code", json_str Names.w_ticket_close_failed); ("message", json_str msg) ] in
    ([ ("closed_tickets", `List []); ("skipped_tickets", `List []) ], [ warn ])

let do_publish_only opts id =
  let* () =
    if id.decider_human then Ok ()
    else cli_error Names.e_human_required (`Assoc [])
           "Publishing a release requires a human decision (BP3_DECIDER=human)." 1 in
  let* manifest_opt = load_manifest () in
  let manifest_target =
    match manifest_opt with Some cfg -> cfg.Backpack.release_target | None -> None in
  let* (mode, quest_opt, tag, target, commit) =
    match opts.tag, opts.quest with
    | Some t, None ->
        let ttype, c1 = git_out [ "cat-file"; "-t"; t ] in
        let* () = if c1 = 0 then Ok () else cli_not_found "tag" t in
        let* () =
          if ttype = "tag" then Ok ()
          else cli_error Names.e_illegal_edge (`Assoc [ ("tag", json_str t) ])
                 ("Tag " ^ t ^ " is not an annotated tag.") 1 in
        let* sha = match ref_tip t with Some s -> Ok s | None -> cli_not_found "tag" t in
        let* tgt = detect_target_branch (first_some opts.target manifest_target) in
        Ok ("commit", None, t, tgt, sha)
    | None, Some q ->
        let* () = check_slug_r q in
        (match fold_quest q with
         | None -> cli_not_found "quest" q
         | Some (_, _, _, _, text) ->
             (match quest_promoted_info text with
              | Some (Some t, Some c, tgt_opt) ->
                  let* tgt = detect_target_branch (first_some opts.target (first_some tgt_opt manifest_target)) in
                  Ok ("quest", Some q, t, tgt, c)
              | _ ->
                  cli_error Names.e_illegal_edge (`Assoc [ ("quest", json_str q) ])
                    "Quest has no local release tag to publish." 1))
    | Some _, Some _ -> cli_usage "pass either <quest> or --tag with --publish-only, not both"
    | None, None -> cli_usage "--publish-only requires <quest> or --tag <vX.Y.Z>" in
  let* gh_repo =
    match Release.classify_remote (remote_url opts.remote) with
    | Release.GitHub r -> Ok r
    | Release.Local_tag ->
        cli_usage ("--publish-only requires a GitHub remote on " ^ opts.remote) in
  let body, _ = git_out [ "for-each-ref"; "--format=%(contents)"; "refs/tags/" ^ tag ] in
  let title = title_from_tag_body tag body in
  let* url =
    push_and_create_gh_release ~remote:opts.remote ~target ~tag ~repo:gh_repo
      ~title ~body ~commit in
  let ver = match Release.parse_semver_tag tag with
    | Some sv -> Some (Release.format_semver sv) | None -> None in
  let v = `Assoc [
    ("ok", `Bool true);
    ("mode", json_str mode);
    ("quest", opt_json quest_opt);
    ("state", (if quest_opt <> None then json_str "landed" else `Null));
    ("target", json_str target);
    ("previous_tag", `Null);
    ("version", opt_json ver);
    ("tag", json_str tag);
    ("bump", `Null);
    ("commit", json_str commit);
    ("release_kind", json_str "github");
    ("repo", json_str gh_repo);
    ("release_url", opt_json url);
    ("installed_prefix", `Null);
    ("dry_run", `Bool false);
    ("publish_only", `Bool true);
    ("notes", json_str body);
  ] in
  emit_verdict ~fmt:opts.fmt v;
  Ok 0

let release_commit_msg ~quest_opt ~tag_opt ~subject ~body_summary =
  let subj =
    match tag_opt, quest_opt with
    | Some t, Some q -> Printf.sprintf "chore(release): %s (%s)" t q
    | Some t, None -> Printf.sprintf "chore(release): %s" t
    | None, Some q -> Printf.sprintf "chore(promote): %s" q
    | None, None -> "chore(release): " ^ subject in
  Printf.sprintf "%s\n\n%s\n" subj body_summary

let run_result ?on_map ?on_release_deploy argv id : (int, cli_err) result =
  let* opts = parse_args argv in
  if opts.help then (print_string help_release; Ok 0)
  else if opts.map <> None then
    let* () =
      if opts.quest <> None || opts.commit <> None then
        cli_usage "--map cannot be combined with <quest> or --commit"
      else Ok () in
    let* () =
      if opts.publish_only || opts.tag <> None then
        cli_usage "--map cannot be combined with --publish-only or --tag"
      else Ok () in
    (match on_map with
     | Some f -> f opts id
     | None -> cli_usage "map release handler unavailable")
  else if opts.dry_run && opts.publish_only then
    cli_usage "--dry-run and --publish-only cannot be combined"
  else if opts.publish_only then do_publish_only opts id
  else if opts.tag <> None then
    cli_usage "--tag is only valid with --publish-only"
  else if opts.quest <> None && opts.commit <> None then
    cli_usage "pass either <quest> or --commit <sha>, not both"
  else if opts.quest = None && opts.commit = None then
    cli_usage "expected bp3 release <quest>, bp3 release --map <slug>, or bp3 release --commit <sha>"
  else
    let mode = if opts.quest <> None then "quest" else "commit" in
    let* () =
      if not opts.dry_run && not id.decider_human then
        cli_error Names.e_human_required (`Assoc [ ("mode", json_str mode) ])
          "Releasing requires a human decision (BP3_DECIDER=human); use --dry-run to preview." 1
      else Ok () in
    let* manifest_opt = load_manifest () in
    let manifest_target =
      match manifest_opt with Some cfg -> cfg.Backpack.release_target | None -> None in
    let* target = detect_target_branch (first_some opts.target manifest_target) in
    let target_ref = "refs/heads/" ^ target in

    (* Mode-specific validation and source resolution *)
    let* (source_tip, qs_from_st, node_summaries, quest_path_opt, meta_opt, closes_tickets) =
      match opts.quest, opts.commit with
      | Some q, None ->
          let* () = check_slug_r q in
          let* (qrow, qs, _, _, qtext) =
            match fold_quest q with Some v -> Ok v | None -> cli_not_found "quest" q in
          let* () =
            if qs.st = "deleted" || qrow.Store_db.q_status = "canceled" then
              cli_error Names.e_illegal_edge (`Assoc [ ("quest", json_str q); ("state", json_str "deleted") ])
                "Cannot release a deleted quest." 1
            else Ok () in
          let* () =
            match quest_promoted_info qtext with
            | Some (ptag, pcommit, _) ->
                cli_error Names.e_already_promoted
                  (`Assoc [ ("quest", json_str q); ("tag", opt_json ptag);
                            ("commit", opt_json pcommit) ])
                  "Quest was already released; use --publish-only to retry GitHub publishing." 1
            | None when qrow.Store_db.q_status = "landed" ->
                cli_error Names.e_already_promoted
                  (`Assoc [ ("quest", json_str q); ("tag", opt_json qrow.Store_db.q_release_tag);
                            ("commit", `Null) ])
                  "Quest was already released; use --publish-only to retry GitHub publishing." 1
            | None -> Ok () in
          let nodes = list_nodes q in
          let folded = List.map (fun n ->
            match fold_node q n with
            | Some (_, s, _) -> (n, s)
            | None -> (n, fresh_state ())) nodes in
          let pending =
            List.filter_map (fun (n, s) ->
              if s.st <> "landed" && s.st <> "deleted" then Some n else None) folded in
          let* () =
            if folded = [] || pending <> [] then
              cli_error Names.e_not_ready
                (`Assoc [ ("quest", json_str q);
                          ("pending_nodes", `List (List.map json_str pending)) ])
                "All quest nodes must be landed or deleted (goal_fin) before releasing." 1
            else Ok () in
          let work_ref = "refs/heads/" ^ Layout.work_branch q in
          let* src =
            match ref_tip work_ref with
            | Some s -> Ok s
            | None -> head_sha_r () in
          let qjson_path = Store.quest_json_path q in
          let meta =
            match git_show src qjson_path with
            | Some raw -> Release.parse_quest_json raw
            | None -> Release.empty_quest_meta in
          let* ct_ids =
            match meta.Release.closes_tickets with
            | Ok ids -> Ok ids
            | Error errs ->
                cli_error Names.e_invalid_spec
                  (`Assoc [ ("quest", json_str q); ("file", json_str qjson_path);
                            ("errors", `List (List.map json_str errs)) ])
                  ("Invalid closes_tickets in " ^ qjson_path ^ ": " ^ String.concat "; " errs) 1 in
          let target_qstatus =
            match git_show ("refs/heads/" ^ target) qjson_path with
            | Some raw -> (Release.parse_quest_json raw).Release.status
            | None -> None in
          let* () =
            if meta.Release.status = Some "landed" || target_qstatus = Some "landed" then
              cli_error Names.e_already_promoted
                (`Assoc [ ("quest", json_str q); ("tag", opt_json qrow.Store_db.q_release_tag);
                          ("commit", `Null) ])
                "Quest quest.json is already stamped status: landed on target; reconcile bp3.sqlite or use --publish-only instead of cutting a duplicate release." 1
            else Ok () in
          let summaries =
            List.filter_map (fun (n, s) ->
              if s.st = "deleted" then None
              else
                let subj = match s.last_commit with Some c -> commit_subject c | None -> "" in
                Some { Release.node_id = n; state = s.st; commit = s.last_commit; subject = subj })
              folded in
          Ok (src, qs.st, summaries, Some qjson_path, Some meta, ct_ids)
      | None, Some raw_sha ->
          let* full = match resolve_commit raw_sha with
            | Some f -> Ok f
            | None ->
                cli_error Names.e_commit_mismatch (`Assoc [ ("commit", json_str raw_sha) ])
                  "Commit does not exist; pass a valid commit SHA." 1 in
          Ok (full, "", [], None, None, [])
      | _ -> cli_usage "invalid release arguments" in

    (* Effective lifecycle resolution (quest > map > repo; zero silent defaults) *)
    let repo_lc = Option.map (fun (cfg : Backpack.t) -> cfg.lifecycle) manifest_opt in
    let* effective_lifecycle =
      match mode, opts.quest with
      | "quest", Some q ->
          let quest_lc =
            match meta_opt with
            | Some m -> Option.bind m.Release.lifecycle Backpack.lifecycle_of_string
            | None -> None in
          let map_lcs =
            match Brief.enclosing_maps_at_commit ~commit:source_tip ~quest:q with
            | [] -> Brief.enclosing_maps_on_disk ~root:(current_root ()) ~quest:q
            | xs -> xs in
          (match Quest_spec.resolve_lifecycle ~quest_lc ~map_lcs ~repo_lc with
           | Ok r -> Ok r
           | Error (`Ambiguous ids) ->
               cli_error Names.e_ambiguous_map
                 (`Assoc [ ("quest", json_str q); ("maps", `List (List.map json_str ids)) ])
                 ("Conflicting lifecycle across enclosing maps (" ^ String.concat ", " ids
                  ^ "); set explicit lifecycle in quest.json.") 1)
      | _ ->
          Ok (Option.map (fun lc -> (lc, Quest_spec.Repo_src)) repo_lc) in

    (* Bump resolution with pre-prod soft-clamp (release.1) *)
    let* (declared_bump, explicit_bump) =
      match mode, opts.bump, meta_opt with
      | "quest", Some b_str, m_opt ->
          let* expl = match Release.parse_bump b_str with
            | Some b -> Ok b
            | None -> cli_usage ("invalid --bump: " ^ b_str ^ " (expected major|minor|patch|none)") in
          let decl =
            match m_opt with
            | Some m ->
                (match Option.bind m.Release.bump Release.parse_bump with
                 | Some b -> b
                 | None -> expl)
            | None -> expl in
          Ok (decl, Some expl)
      | "quest", None, Some m ->
          (match m.Release.bump with
           | Some b_str ->
               (match Release.parse_bump b_str with
                | Some b -> Ok (b, None)
                | None ->
                    cli_error Names.e_bump_missing (`Assoc [ ("bump", json_str b_str) ])
                      ("Invalid quest.json bump: " ^ b_str ^ "; pass --bump major|minor|patch|none.") 1)
           | None ->
               cli_error Names.e_bump_missing (`Assoc [ ("quest", opt_json opts.quest) ])
                 "No bump in quest.json; add bump or pass --bump major|minor|patch|none." 1)
      | "commit", Some b_str, _ ->
          (match Release.parse_bump b_str with
           | Some Release.None_bump -> cli_usage "--bump none is not valid for --commit releases"
           | Some b -> Ok (b, Some b)
           | None -> cli_usage ("invalid --bump: " ^ b_str ^ " (expected major|minor|patch)"))
      | "commit", None, _ -> Ok (Release.Patch, None)
      | _ -> cli_usage "unable to resolve bump" in
    let (bump, clamp_warn) =
      Release.resolve_bump ~lifecycle:effective_lifecycle ~declared_bump ~explicit_bump in
    let lc_fields =
      match effective_lifecycle with
      | Some (lc, src) ->
          [ ("lifecycle", json_str (Backpack.lifecycle_to_string lc));
            ("lifecycle_source", json_str (Quest_spec.lifecycle_source_to_string src)) ]
      | None ->
          [ ("lifecycle", `Null);
            ("lifecycle_source", `Null) ] in
    let clamp_warnings =
      match clamp_warn with
      | Some cw -> [ Release.clamp_warning_to_json cw ]
      | None -> [] in

    let max_attempts = 3 in
    let rec try_release attempt =
      let* target_tip =
        match ref_tip target_ref with
        | Some s -> Ok s
        | None -> cli_not_found "branch" target in
      let target_wts = worktrees_on_branch target_ref in
      let* () =
        if opts.dry_run then Ok ()
        else
          let* () = check_clean_dir (current_root ()) in
          result_iter check_clean_dir target_wts in

      let* (strategy, drift, base_tree, parents, verified_merged) =
        if is_ancestor target_tip source_tip then
          Ok ("fast_forward", Release.None_drift, source_tip, [ source_tip ], "none")
        else
          let* () =
            if opts.ff_only then
              cli_error Names.e_not_fast_forward
                (`Assoc [ ("target", json_str target); ("target_tip", json_str target_tip);
                          ("source_tip", json_str source_tip) ])
                ("Target branch " ^ target ^ " moved ahead of source commit (--ff-only). Rebase onto "
                 ^ target ^ ", re-verify, and retry.") 1
            else Ok () in
          match git_merge_tree ~ours:target_tip ~theirs:source_tip with
          | Error (`Conflict cs) ->
              cli_error Names.e_merge_conflict
                (`Assoc [ ("target", json_str target); ("target_tip", json_str target_tip);
                          ("source_tip", json_str source_tip);
                          ("conflicts", `List (List.map json_str cs)) ])
                ("In-memory merge with " ^ target ^ " conflicted; resolve conflicts and retry.") 1
          | Error (`Git_error detail) ->
              cli_error Names.e_stale_world
                (`Assoc [ ("target", json_str target); ("detail", json_str detail) ])
                "git merge-tree failed while preparing CAS merge." 1
          | Ok merged_tree ->
              let d = match git_drifted_files ~source_tip ~target_tip with
                | Ok drifted -> Release.classify_drift ~quest:opts.quest drifted
                | Error () -> Release.Code in
              let* verified =
                if opts.dry_run then Ok "none"
                else verify_merged_tree ~merged_tree ~parents:[ target_tip; source_tip ] ~drift:d ~attempt in
              Ok ("merge", d, merged_tree, [ target_tip; source_tip ], verified) in

      let prev_sv = Release.latest_semver_tag (list_v_tags ()) in
      let prev_tag = Option.map Release.format_tag prev_sv in
      let next_sv = Release.next_semver prev_sv bump in
      let next_ver = Option.map Release.format_semver next_sv in
      let tag_opt = Option.map Release.format_tag next_sv in
      let gh_repo =
        if opts.no_gh || tag_opt = None then None
        else match Release.classify_remote (remote_url opts.remote) with
          | Release.GitHub r -> Some r
          | Release.Local_tag -> None in
      let release_kind =
        match tag_opt, gh_repo with
        | None, _ -> "none"
        | Some _, Some _ -> "github"
        | Some _, None -> "git_tag" in

      let commits = commits_since prev_tag source_tip in
      let notes =
        match opts.quest, meta_opt with
        | Some q, Some meta ->
            let quest_path =
              Option.value quest_path_opt ~default:(Store.quest_json_path q) in
            Release.render_what_changed_for ~quest_path ~quest:q
              ~tag:(Option.value tag_opt ~default:q) ~prev_tag ~meta
              ~nodes:node_summaries ~commit_subjects:commits
        | _ ->
            Release.render_commit_what_changed ~sha:source_tip
              ~subject:(commit_subject source_tip) ~body:(commit_body source_tip)
              ~tag:(Option.value tag_opt ~default:(Release.short_sha source_tip))
              ~prev_tag ~commit_subjects:commits in

      let kept_desk_json (run_id, path, reason) =
        `Assoc [ ("run_id", json_str run_id); ("path", json_str path);
                 ("reason", json_str reason) ] in
      let cleanup_fields ?(extra_warnings = []) released kept branch_deleted warnings =
        let all_warnings = extra_warnings @ List.map json_str warnings in
        [ ("released_desks", `List (List.map json_str released));
          ("kept_desks", `List (List.map kept_desk_json kept));
          ("branch_deleted", `Bool branch_deleted) ]
        @ (if all_warnings = [] then []
           else [ ("warnings", `List all_warnings) ]) in

      if opts.dry_run then begin
        let (ticket_fields, ticket_warnings) =
          match opts.quest with
          | Some q ->
              let treasons = ticket_close_reason ~label:q ~tag_opt ~commit:source_tip in
              close_tickets_fields ~dry_run:true ~reason:treasons ~ids:closes_tickets
          | None -> ([], []) in
        let extra_warnings =
          (if manifest_opt = None then [ Backpack.warning_no_repo_config () ] else [])
          @ clamp_warnings @ ticket_warnings in
        let (released_desks, kept_desks, branch_deleted, warnings) =
          match opts.quest with
          | Some q -> Worktree.cleanup_quest ~quest:q ~target ~source_tip ~dry_run:true
          | None -> ([], [], false, []) in
        let v = `Assoc ([
          ("ok", `Bool true);
          ("mode", json_str mode);
          ("quest", opt_json opts.quest);
          ("state", (if opts.quest <> None then json_str "landed" else `Null));
        ] @ lc_fields @ [
          ("target", json_str target);
          ("strategy", json_str strategy);
          ("drift_kind", json_str (Release.drift_kind_to_string drift));
          ("verified_merged", json_str verified_merged);
          ("conflicts", `List []);
          ("attempts", `Int attempt);
          ("previous_tag", opt_json prev_tag);
          ("version", opt_json next_ver);
          ("tag", opt_json tag_opt);
          ("declared_bump", json_str (Release.bump_to_string declared_bump));
          ("bump", json_str (Release.bump_to_string bump));
          ("commit", json_str source_tip);
          ("release_kind", json_str release_kind);
          ("repo", opt_json gh_repo);
          ("release_url", `Null);
          ("installed_prefix", `Null);
          ("deploy_status", json_str "skipped");
          ("deployments", `List []);
          ("dry_run", `Bool true);
          ("notes", json_str notes.Release.body);
        ] @ ticket_fields
          @ cleanup_fields ~extra_warnings released_desks kept_desks branch_deleted warnings) in
        emit_verdict ~fmt:opts.fmt v;
        Ok 0
      end else begin
        let quest_files =
          match opts.quest with
          | None -> []
          | Some q ->
              let qj_path = Store.quest_json_path q in
              (match git_show base_tree qj_path with
               | Some raw ->
                   (match Quest_spec.rewrite_quest_status_json ~new_status:"landed" raw with
                    | Ok updated when updated <> raw -> [ (qj_path, updated) ]
                    | _ -> [])
               | None -> []) in
        let* ver_files =
          match next_ver with
          | None -> Ok []
          | Some nv ->
              if repo_mode () = "self" then
                match git_show base_tree "src/quest/gitx.ml" with
                | Some gitx_txt ->
                    (match Release.sync_bp3_version ~new_version:nv gitx_txt with
                     | Ok updated -> Ok [ ("src/quest/gitx.ml", updated) ]
                     | Error msg -> cli_error Names.e_stale_world (`Assoc [ ("detail", json_str msg) ]) msg 1)
                | None -> Ok []
              else
                match git_show base_tree "VERSION" with
                | Some _ -> Ok [ ("VERSION", nv ^ "\n") ]
                | None -> Ok [] in
        let files = quest_files @ ver_files in
        let* new_tip =
          if strategy = "fast_forward" && files = [] then Ok source_tip
          else
            let msg =
              release_commit_msg ~quest_opt:opts.quest ~tag_opt
                ~subject:(commit_subject source_tip) ~body_summary:notes.Release.body in
            plumbing_commit ~base_tree ~parents ~files ~msg in
        let* tag_obj_opt =
          match tag_opt with
          | Some t ->
              let+ obj = plumbing_mktag ~commit:new_tip ~tag:t ~message:notes.Release.body in
              Some obj
          | None -> Ok None in

        let* () =
          if opts.quest <> None then Store.check_write_ready_r ()
          else Ok () in

        match try_atomic_cas_update ~target ~new_tip ~old_target_tip:target_tip ~tag_opt ~tag_obj_opt with
        | Error err_s ->
            if attempt >= max_attempts then
              cli_error Names.e_stale_world
                (`Assoc [ ("target", json_str target); ("tag", opt_json tag_opt);
                          ("attempts", `Int attempt); ("detail", json_str err_s) ])
                "Target branch moved or release tag already exists; re-read and retry." 1
            else try_release (attempt + 1)
        | Ok () ->
            sync_clean_worktrees target_wts;
            let* () =
              match opts.quest with
              | Some q ->
                  let reason = match opts.reason with
                    | Some r when r <> "" -> r
                    | _ -> "release " ^ q in
                  (match append_quest_promote_line ~quest:q ~from_st:qs_from_st ~commit:new_tip
                           ~tag:tag_opt ~bump_str:(Release.bump_to_string bump) ~target
                           ~release_kind ~reason ~id with
                   | Ok () -> Ok ()
                   | Error e ->
                       Error { e with
                         ce_guidance =
                           Printf.sprintf
                             "%s (Note: git %s already advanced to %s%s; reconcile bp3.sqlite before retrying.)"
                             e.ce_guidance target new_tip
                             (match tag_opt with Some t -> " and tagged " ^ t | None -> "") })
              | None -> Ok () in
            let (ticket_fields, ticket_warnings) =
              match opts.quest with
              | Some q ->
                  let treasons = ticket_close_reason ~label:q ~tag_opt ~commit:new_tip in
                  close_tickets_fields ~dry_run:false ~reason:treasons ~ids:closes_tickets
              | None -> ([], []) in
            let* release_url =
              match tag_opt, gh_repo with
              | Some t, Some r ->
                  push_and_create_gh_release ~remote:opts.remote ~target ~tag:t ~repo:r
                    ~title:notes.Release.title ~body:notes.Release.body ~commit:new_tip
              | _ -> Ok None in
            let (released_desks, kept_desks, branch_deleted, warnings) =
              match opts.quest with
              | Some q -> Worktree.cleanup_quest ~quest:q ~target ~source_tip:new_tip ~dry_run:false
              | None -> ([], [], false, []) in
            let decider = Store.decider_to_string id.decider in
            let* (installed_prefix, pd) =
              run_post_tag_deploy ?on_release_deploy ~opts ~target_wts ~tag_opt
                ~next_ver ~new_tip ~decider () in
            if pd.pd_status = "failed" then begin
              let v =
                deploy_failure_verdict ~tag_opt ~commit:new_tip
                  ~released_desks ~kept_desks ~branch_deleted ~pd in
              emit_verdict ~fmt:opts.fmt v;
              Ok 1
            end else begin
              let v = `Assoc ([
                ("ok", `Bool true);
                ("mode", json_str mode);
                ("quest", opt_json opts.quest);
                ("state", (if opts.quest <> None then json_str "landed" else `Null));
              ] @ lc_fields @ [
                ("target", json_str target);
                ("strategy", json_str strategy);
                ("drift_kind", json_str (Release.drift_kind_to_string drift));
                ("verified_merged", json_str verified_merged);
                ("attempts", `Int attempt);
                ("previous_tag", opt_json prev_tag);
                ("version", opt_json next_ver);
                ("tag", opt_json tag_opt);
                ("declared_bump", json_str (Release.bump_to_string declared_bump));
                ("bump", json_str (Release.bump_to_string bump));
                ("commit", json_str new_tip);
                ("release_kind", json_str release_kind);
                ("repo", opt_json gh_repo);
                ("release_url", opt_json release_url);
                ("installed_prefix", opt_json installed_prefix);
                ("deploy_status", json_str pd.pd_status);
                ("deployments", `List pd.pd_deployments);
                ("dry_run", `Bool false);
                ("notes", json_str notes.Release.body);
              ] @ ticket_fields
                @ cleanup_fields ~extra_warnings:(clamp_warnings @ ticket_warnings) released_desks kept_desks branch_deleted warnings) in
              emit_verdict ~fmt:opts.fmt v;
              Ok 0
            end
      end in
    try_release 1

let run ?on_map ?on_release_deploy argv id =
  unwrap_cli_result (run_result ?on_map ?on_release_deploy argv id)
