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
  ticket : int option;
  bump : string option;
  target : string option;
  remote : string;
  reason : string option;
  tag : string option;
  no_gh : bool;
  no_install : bool;
  ff_only : bool;
  dry_run : bool;
  auto : bool;
  publish_only : bool;
  progress : bool;
  skip_verify : bool;
  ack_session : string option;
  ack_step : int option;
  preview_digest : string option;
  fmt : string;
  help : bool;
}

let help_release =
  "bp3 release - atomic CAS quest/map promotion and semver release (GitHub Release or annotated git tag):\n\
  \  bp3 release <quest> [--bump major|minor|patch|none] [--target <branch>] [--remote <name>] [--reason <text>] [--ff-only] [--no-gh] [--no-deploy] [--dry-run | --auto] [--progress] [--skip-verify] [--ack-session <id> --ack-step <n> --preview-digest <hex>] [--format json|table]\n\
  \  bp3 release --map <slug> [--bump major|minor|patch|none] [--target <branch>] [--remote <name>] [--reason <text>] [--ff-only] [--no-gh] [--no-deploy] [--dry-run] [--progress] [--skip-verify] [--ack-session <id> --ack-step <n> --preview-digest <hex>] [--format json|table]\n\
  \  bp3 release --commit <sha> [--ticket <id>] [--bump patch|minor|major] [--target <branch>] [--remote <name>] [--reason <text>] [--ff-only] [--no-gh] [--no-deploy] [--dry-run | --auto] [--progress] [--skip-verify] [--ack-session <id> --ack-step <n> --preview-digest <hex>] [--format json|table]\n\
  \  bp3 release (<quest> | --tag <vX.Y.Z>) --publish-only [--target <branch>] [--remote <name>] [--progress] [--format json|table]\n\
  Requires BP3_DECIDER=human, verified chat-LGTM flags (--ack-session, --ack-step, --preview-digest), or --auto on an eligible opted-in alpha/beta quest or --commit --ticket <id> (--dry-run is read-only; --publish-only requires BP3_DECIDER=human). --skip-verify is an owner-gated override requiring non-empty --reason (and a matching --skip-verify --dry-run preview digest for chat-LGTM) that skips merged-tree make verification and records verified_merged=skipped in JSON and release notes. --no-install is an alias for --no-deploy. Pass --progress on piped non-TTY hosts (such as Pi) to stream concise flushed stderr phase updates and periodic verification heartbeats while keeping stdout single-JSON (--dry-run stays silent even with --progress).\n\
  Example: BP3_DECIDER=human bp3 release 2026-11-23-quest-promote-release\n\
  Pi example: BP3_DECIDER=human bp3 release 2026-11-23-quest-promote-release --progress\n"

let parse_args args : (opts, cli_err) result =
  let init = {
    quest = None; map = None; commit = None; ticket = None; bump = None; target = None;
    remote = "origin"; reason = None; tag = None;
    no_gh = false; no_install = false; ff_only = false;
    dry_run = false; auto = false; publish_only = false; progress = false; skip_verify = false;
    ack_session = None; ack_step = None; preview_digest = None;
    fmt = "json"; help = false;
  } in
  let rec loop seen_remote fmt_opt acc args =
    match Db.split_opt_value "--format" args with
    | Some (Error msg) -> cli_usage msg
    | Some (Ok (v, rest)) ->
        if fmt_opt <> None then cli_usage "duplicate flag --format"
        else loop seen_remote (Some v) acc rest
    | None -> (
        match args with
        | [] ->
            (match
               Db.resolve_format ~default_tty:"json" ~default_pipe:"json"
                 ~allowed:[ "json"; "table" ] ~stdout_is_tty:false fmt_opt
             with
             | Ok fmt -> Ok { acc with fmt }
             | Error msg -> cli_usage msg)
        | ("-h" | "--help") :: _ -> Ok { acc with help = true }
        | "--map" :: v :: rest ->
            if acc.map <> None then cli_usage "duplicate flag --map"
            else loop seen_remote fmt_opt { acc with map = Some v } rest
        | "--commit" :: v :: rest ->
            if acc.commit <> None then cli_usage "duplicate flag --commit"
            else loop seen_remote fmt_opt { acc with commit = Some v } rest
        | "--ticket" :: v :: rest ->
            if acc.ticket <> None then cli_usage "duplicate flag --ticket"
            else
              (match int_of_string_opt (String.trim v) with
               | Some n when n >= 1 -> loop seen_remote fmt_opt { acc with ticket = Some n } rest
               | _ -> cli_usage "--ticket must be a positive integer")
        | "--bump" :: v :: rest ->
            if acc.bump <> None then cli_usage "duplicate flag --bump"
            else loop seen_remote fmt_opt { acc with bump = Some v } rest
        | "--target" :: v :: rest ->
            if acc.target <> None then cli_usage "duplicate flag --target"
            else loop seen_remote fmt_opt { acc with target = Some v } rest
        | "--remote" :: v :: rest ->
            if seen_remote then cli_usage "duplicate flag --remote"
            else loop true fmt_opt { acc with remote = v } rest
        | "--reason" :: v :: rest ->
            if acc.reason <> None then cli_usage "duplicate flag --reason"
            else loop seen_remote fmt_opt { acc with reason = Some v } rest
        | "--tag" :: v :: rest ->
            if acc.tag <> None then cli_usage "duplicate flag --tag"
            else loop seen_remote fmt_opt { acc with tag = Some v } rest
        | "--ack-session" :: v :: rest ->
            let t = String.trim v in
            if acc.ack_session <> None then cli_usage "duplicate flag --ack-session"
            else if t = "" then cli_usage "--ack-session must be non-empty"
            else if String.lowercase_ascii t = "latest" then
              cli_usage "--ack-session must name an explicit session id (latest is refused)"
            else loop seen_remote fmt_opt { acc with ack_session = Some t } rest
        | "--ack-step" :: v :: rest ->
            if acc.ack_step <> None then cli_usage "duplicate flag --ack-step"
            else
              (match int_of_string_opt v with
               | Some n when n >= 0 -> loop seen_remote fmt_opt { acc with ack_step = Some n } rest
               | _ -> cli_usage "--ack-step must be a non-negative integer")
        | "--preview-digest" :: v :: rest ->
            let t = String.trim v in
            if acc.preview_digest <> None then cli_usage "duplicate flag --preview-digest"
            else if t = "" then cli_usage "--preview-digest must be non-empty"
            else loop seen_remote fmt_opt { acc with preview_digest = Some t } rest
        | "--no-gh" :: rest ->
            if acc.no_gh then cli_usage "duplicate flag --no-gh"
            else loop seen_remote fmt_opt { acc with no_gh = true } rest
        | ("--no-deploy" | "--no-install") :: rest ->
            if acc.no_install then cli_usage "cannot duplicate or combine --no-deploy and --no-install"
            else loop seen_remote fmt_opt { acc with no_install = true } rest
        | "--ff-only" :: rest ->
            if acc.ff_only then cli_usage "duplicate flag --ff-only"
            else loop seen_remote fmt_opt { acc with ff_only = true } rest
        | "--dry-run" :: rest ->
            if acc.dry_run then cli_usage "duplicate flag --dry-run"
            else loop seen_remote fmt_opt { acc with dry_run = true } rest
        | "--auto" :: rest ->
            if acc.auto then cli_usage "duplicate flag --auto"
            else loop seen_remote fmt_opt { acc with auto = true } rest
        | "--publish-only" :: rest ->
            if acc.publish_only then cli_usage "duplicate flag --publish-only"
            else loop seen_remote fmt_opt { acc with publish_only = true } rest
        | "--progress" :: rest ->
            if acc.progress then cli_usage "duplicate flag --progress"
            else loop seen_remote fmt_opt { acc with progress = true } rest
        | "--skip-verify" :: rest ->
            if acc.skip_verify then cli_usage "duplicate flag --skip-verify"
            else loop seen_remote fmt_opt { acc with skip_verify = true } rest
        | ("--map" | "--commit" | "--ticket" | "--bump" | "--target" | "--remote" | "--reason"
          | "--tag" | "--ack-session" | "--ack-step" | "--preview-digest") :: [] ->
            cli_usage "flag needs a value"
        | f :: _ when String.length f >= 1 && f.[0] = '-' ->
            cli_usage ("unknown flag: " ^ f)
        | pos :: rest ->
            if acc.quest <> None then cli_usage ("unexpected extra positional: " ^ pos)
            else loop seen_remote fmt_opt { acc with quest = Some pos } rest) in
  let* parsed = loop false None init args in
  if parsed.help then Ok parsed
  else
    let any_ack =
      parsed.ack_session <> None || parsed.ack_step <> None || parsed.preview_digest <> None in
    let all_ack =
      parsed.ack_session <> None && parsed.ack_step <> None && parsed.preview_digest <> None in
    if any_ack && parsed.publish_only then
      cli_usage "--publish-only requires manual BP3_DECIDER=human and cannot be combined with --ack-session/--ack-step/--preview-digest"
    else if any_ack && parsed.dry_run then
      cli_usage "--dry-run cannot be combined with --ack-session/--ack-step/--preview-digest"
    else if any_ack && not all_ack then
      cli_usage "--ack-session, --ack-step, and --preview-digest must all be passed together"
    else if parsed.auto && parsed.dry_run then
      cli_usage "--auto cannot be combined with --dry-run"
    else if parsed.auto && parsed.map <> None then
      cli_usage "--auto cannot be combined with --map"
    else if parsed.auto && parsed.publish_only then
      cli_usage "--auto cannot be combined with --publish-only"
    else if parsed.auto && parsed.skip_verify then
      cli_usage "--auto cannot be combined with --skip-verify"
    else if parsed.auto && any_ack then
      cli_usage "--auto cannot be combined with --ack-session/--ack-step/--preview-digest"
    else if parsed.auto && Option.bind parsed.bump Release.parse_bump = Some Release.Major then
      cli_usage "--auto cannot be combined with --bump major"
    else if parsed.ticket <> None && (parsed.quest <> None || parsed.map <> None || parsed.publish_only) then
      cli_usage "--ticket is only valid with --commit <sha>"
    else if parsed.ticket <> None && parsed.commit = None then
      cli_usage "--ticket requires --commit <sha>"
    else if parsed.auto && parsed.commit <> None && parsed.ticket = None then
      cli_usage "--commit --auto requires --ticket <id>"
    else if parsed.skip_verify && parsed.publish_only then
      cli_usage "--skip-verify cannot be combined with --publish-only"
    else if parsed.skip_verify && Option.value (Option.map String.trim parsed.reason) ~default:"" = "" then
      cli_usage "--skip-verify requires non-empty --reason explaining why merge verification is bypassed"
    else Ok parsed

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

let opt_json = function Some s -> json_str s | None -> `Null

let default_heartbeat_s = 15.0

let resolve_heartbeat_s () =
  match Db.getenv_opt "BP3_RELEASE_HEARTBEAT_S" with
  | Some raw ->
      (match float_of_string_opt (String.trim raw) with
       | Some v when Float.is_finite v && v >= 0.1 && v <= 300.0 -> v
       | _ -> default_heartbeat_s)
  | None -> default_heartbeat_s

type progress = {
  pr_emit : string -> unit;
  pr_heartbeat_s : float option;
}

(* Stateless plain-text stderr phase progress writer. Disabled on --dry-run
   (even with --progress) and on non-TTY stderr unless --progress is passed,
   so stdout stays clean JSON and default pipes/dry-run emit 0 bytes. *)
let mk_progress ~dry_run ~force ?heartbeat_s () =
  let on =
    (not dry_run)
    && (force || (try Unix.isatty Unix.stderr with Unix.Unix_error _ -> false)) in
  let pr_emit msg = if on then Printf.eprintf "bp3 release: %s\n%!" msg in
  let pr_heartbeat_s = if on then heartbeat_s else None in
  { pr_emit; pr_heartbeat_s }

(* Default self-mode tag-gated local $PREFIX install (sync.1).
   Runs only on tagged releases in self mode (never on untagged commits),
   building/installing from install_root (the synced target worktree when
   checked out, else root) so bp3 release works from either master or a desk. *)
let default_self_install ~install_root ~tag ~version ~commit : (string option, cli_err) result =
  let prefix =
    match Db.getenv_opt "PREFIX" with
    | Some p when p <> "" -> p
    | _ ->
        let home = match Db.getenv_opt "HOME" with Some h -> h | None -> "." in
        Filename.concat home ".local" in
  let install_script = Filename.concat install_root "scripts/install-bp3.sh" in
  let env = [ "PREFIX=" ^ prefix ] in
  let fail detail =
    cli_error Names.e_install_failed
      (`Assoc [ ("tag", json_str tag); ("version", json_str version);
                ("commit", json_str commit); ("prefix", json_str prefix);
                ("local_tagged", `Bool true); ("detail", json_str detail) ])
      "Local release tag succeeded, but local install to PREFIX failed; run make release && make install." 1 in
  match Db.getenv_opt "BP3_RELEASE_ARTIFACT" with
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

let has_host_on_release_deploy install_root =
  match Backpack.load_opt install_root with
  | Ok (Some cfg) ->
      Backpack.has_domain Backpack.Llm_tool cfg
      || (match cfg.Backpack.deployment with
          | None -> false
          | Some dm ->
              List.exists
                (fun (dt : Backpack.deploy_target) -> dt.dt_trigger = Backpack.On_release)
                dm.dm_targets)
  | Ok None | Error _ -> false

let run_post_tag_deploy ?on_release_deploy ~(opts : opts) ~target_wts ~tag_opt ~next_ver ~new_tip ~decider ~progress ()
  : (string option * post_deploy_summary, cli_err) result =
  let env_skip =
    Db.getenv_opt "BP3_RELEASE_NO_DEPLOY" = Some "1"
    || Db.getenv_opt "BP3_RELEASE_NO_INSTALL" = Some "1" in
  let skip = opts.no_install || env_skip in
  let install_root = match target_wts with wt :: _ -> wt | [] -> current_root () in
  match repo_mode (), tag_opt, next_ver with
  | "self", Some t, Some nv when not skip ->
      progress.pr_emit (Printf.sprintf "deploy: installing bp3 %s..." t);
      let+ pref = !self_install_hook ~install_root ~tag:t ~version:nv ~commit:new_tip in
      (pref, { skipped_deploy_summary with pd_status = "ok" })
  | _, Some t, Some _ when not skip ->
      (match on_release_deploy with
       | Some f ->
           if has_host_on_release_deploy install_root then
             progress.pr_emit (Printf.sprintf "deploy: rolling out %s..." t);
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

type worktree_blocker = {
  wb_path : string;
  wb_branch : string;
  wb_changed_count : int;
}

let worktree_blocker_to_json b =
  `Assoc [
    ("path", json_str b.wb_path);
    ("branch", json_str b.wb_branch);
    ("changed_count", `Int b.wb_changed_count);
  ]

(* Reuses Worktree.inspect_info deduplicated by Unix.realpath so --dry-run and
   real execution report identical dirty checkout blockers. *)
let collect_worktree_blockers dirs =
  let seen = Hashtbl.create 8 in
  dirs
  |> List.filter_map (fun d ->
       let real = Worktree.canon d in
       if Hashtbl.mem seen real then None
       else begin
         Hashtbl.replace seen real ();
         match Worktree.inspect_info real with
         | Ok info when info.Worktree.idirty ->
             Some {
               wb_path = real;
               wb_branch = info.Worktree.iref;
               wb_changed_count = info.Worktree.ichanged;
             }
         | Ok _ | Error _ -> None
       end)

let check_worktree_blockers blockers =
  match blockers with
  | [] -> Ok ()
  | first :: _ ->
      cli_error Names.e_dirty_tree
        (`Assoc [
          ("path", json_str first.wb_path);
          ("worktree_blockers", `List (List.map worktree_blocker_to_json blockers));
        ])
        ("Worktree is dirty (" ^ first.wb_path ^ "); commit or clean it before releasing.") 1

let repo_slug_of manifest_opt =
  match manifest_opt with
  | Some cfg -> cfg.Backpack.repo
  | None -> Layout.sanitize_repo_slug (Filename.basename (Worktree.main_root ()))

let commit_epoch sha =
  let out, code = git_out [ "show"; "-s"; "--format=%ct"; sha ] in
  if code = 0 then float_of_string_opt (String.trim out) else None

let rec collect_json_strings buf = function
  | `String s ->
      Buffer.add_string buf s;
      Buffer.add_char buf '\n'
  | `Assoc fs -> List.iter (fun (_, v) -> collect_json_strings buf v) fs
  | `List xs -> List.iter (collect_json_strings buf) xs
  | _ -> ()

let raw_step_info ~harness ~line_idx line =
  match Yojson.Safe.from_string line with
  | `Assoc _ as j ->
      (match harness with
       | "pi" ->
           if Util.get_str j "type" "" = "message" then
             let m = Yojson.Safe.Util.member "message" j in
             let role = Util.get_str m "role" "" in
             Some (line_idx + 1, role <> "user", j)
           else None
       | "claude" ->
           let typ = Util.get_str j "type" "" in
           let m = Yojson.Safe.Util.member "message" j in
           let content = Yojson.Safe.Util.member "content" m in
           let is_user_msg = typ = "user" && Claude_tx.is_human_user content j in
           Some (line_idx + 1, not is_user_msg, j)
       | "agy" ->
           let step =
             match Yojson.Safe.Util.member "step_index" j with
             | `Int n -> n
             | _ -> line_idx in
           let typ = Util.get_str j "type" "" in
           Some (step, typ <> "USER_INPUT", j)
       | _ -> None)
  | _ -> None
  | exception Yojson.Json_error _ -> None

let load_unclipped_preceding_preview (sf : Metrics_io.session_file)
    ~(turns : Tx.human_turn list) ~turn_step =
  let prev_human_step =
    List.fold_left
      (fun best (t : Tx.human_turn) ->
         if t.ht_step < turn_step && t.ht_step > best then t.ht_step else best)
      (-1) turns in
  let text_opt =
    match sf.sf_harness with
    | "agy" ->
        (match Metrics_io.read_full_text_opt sf.sf_path with
         | Some full -> Some full
         | None -> Metrics_io.read_file_opt sf.sf_path)
    | _ -> Metrics_io.read_file_opt sf.sf_path in
  match text_opt with
  | None -> (false, "")
  | Some text ->
      let buf = Buffer.create 1024 in
      let step_exists = ref false in
      String.split_on_char '\n' text
      |> List.iteri (fun line_idx raw_ln ->
             let ln = String.trim raw_ln in
             if ln <> "" then
               match raw_step_info ~harness:sf.sf_harness ~line_idx ln with
               | Some (step, is_non_user, j) ->
                   if step = turn_step then step_exists := true;
                   if step > prev_human_step && step < turn_step && is_non_user then
                     collect_json_strings buf j
               | None -> ());
      (!step_exists, Buffer.contents buf)

let check_ack_not_replayed_r ~session_id ~turn_step ~preview_digest =
  let replayed =
    Store.with_repo_read ~default:false (fun db repo_id ->
        Db.query_int db
          "SELECT COUNT(*) FROM release_acks WHERE repo_id = ? AND session_id = ? AND turn_step = ?;"
          [
            Sqlite3.Data.INT (Int64.of_int repo_id);
            Sqlite3.Data.TEXT session_id;
            Sqlite3.Data.INT (Int64.of_int turn_step);
          ] > 0) in
  if replayed then
    cli_error Names.e_ack_replay
      (`Assoc [
        ("session_id", json_str session_id);
        ("turn_step", `Int turn_step);
        ("preview_digest", json_str preview_digest);
      ])
      "Owner release ack (session_id, turn_step) was already consumed; re-preview and obtain a new owner confirmation."
      1
  else Ok ()

let precheck_ack_replay_opts (opts : opts) =
  match opts.ack_session, opts.ack_step, opts.preview_digest with
  | Some sid, Some step, Some dig ->
      let* () = check_ack_not_replayed_r ~session_id:sid ~turn_step:step ~preview_digest:dig in
      (match Metrics_io.find_session_file ~sid ~dirs:[] ~pi_dirs:[] ~agy_dirs:[] with
       | Some sf, _ when sf.sf_sid <> sid ->
           check_ack_not_replayed_r ~session_id:sf.sf_sid ~turn_step:step ~preview_digest:dig
       | _ -> Ok ())
  | _ -> Ok ()

let validate_release_auth ~(opts : opts) ~(id : Store.identity)
    ~(scope : Release.preview_scope) ~computed_digest ~source_commit_ts :
    (Release.release_auth, cli_err) result =
  match opts.ack_session, opts.ack_step, opts.preview_digest with
  | None, None, None ->
      if id.decider_human then Ok Release.Manual_human
      else
        cli_error Names.e_human_required (`Assoc [ ("mode", json_str scope.ps_mode) ])
          "Releasing requires BP3_DECIDER=human or verified chat-LGTM flags (--ack-session, --ack-step, --preview-digest); use --dry-run to preview." 1
  | Some sid, Some step, Some req_digest ->
      let* () = check_ack_not_replayed_r ~session_id:sid ~turn_step:step ~preview_digest:req_digest in
      let* () =
        if String.lowercase_ascii req_digest = String.lowercase_ascii computed_digest then Ok ()
        else
          cli_error Names.e_stale_world
            (`Assoc [
              ("expected_digest", json_str req_digest);
              ("actual_digest", json_str computed_digest);
              ("target", json_str scope.ps_target_id);
            ])
            "Live release state or publish/deploy scope drifted from --preview-digest; re-run bp3 release --dry-run and ask the owner again." 1 in
      let (sf_opt, _ws) = Metrics_io.find_session_file ~sid ~dirs:[] ~pi_dirs:[] ~agy_dirs:[] in
      let* sf =
        match sf_opt with
        | Some sf -> Ok sf
        | None -> cli_not_found "ack-session" sid in
      let* () = check_ack_not_replayed_r ~session_id:sf.sf_sid ~turn_step:step ~preview_digest:req_digest in
      let raw_turns = Metrics_io.read_interactions_of_file sf in
      let* () =
        if Metrics_io.is_cold_subagent_turns raw_turns then
          cli_error Names.e_ack_invalid
            (`Assoc [ ("session_id", json_str sid); ("reason", json_str "cold_subagent_session") ])
            "Referenced session is a cold subagent transcript, not an owner session." 1
        else Ok () in
      let (step_exists, preceding_text) =
        load_unclipped_preceding_preview sf ~turns:raw_turns ~turn_step:step in
      let* turn =
        match List.find_opt (fun (t : Tx.human_turn) -> t.ht_step = step) raw_turns with
        | Some t -> Ok t
        | None ->
            if step_exists then
              cli_error Names.e_ack_invalid
                (`Assoc [ ("session_id", json_str sid); ("turn_step", `Int step);
                          ("reason", json_str "not_owner_turn") ])
                "Referenced transcript step is not an owner-originated human turn." 1
            else
              cli_not_found "ack-step" (string_of_int step) in
      (match Release.verify_release_consent_turn
               ~target_id:scope.ps_target_id ~tag:scope.ps_tag
               ~preview_digest:computed_digest ~source_commit_ts ~preceding_text turn with
       | Ok quote ->
           Ok (Release.Chat_ack {
             ap_session_id = sf.sf_sid;
             ap_turn_step = step;
             ap_preview_digest = computed_digest;
             ap_owner_quote = quote;
             ap_turn_ts = turn.ht_iso;
           })
       | Error reason ->
           cli_error Names.e_ack_invalid
             (`Assoc [
               ("session_id", json_str sf.sf_sid);
               ("turn_step", `Int step);
               ("reason", json_str reason);
             ])
             ("Referenced turn did not provide valid release consent (" ^ reason ^ ").") 1)
  | _ ->
      cli_usage "--ack-session, --ack-step, and --preview-digest must all be passed together"

let claim_release_ack_r ~(scope : Release.preview_scope) ~(id : Store.identity) = function
  | Release.Manual_human | Release.Auto_land _ -> Ok None
  | Release.Chat_ack ap ->
      Store.with_repo_write_r (fun db repo_id ->
          let record = {
            Db.ra_repo_id = repo_id;
            ra_session_id = ap.ap_session_id;
            ra_turn_step = ap.ap_turn_step;
            ra_preview_digest = ap.ap_preview_digest;
            ra_approver = "human";
            ra_executor_decider = Store.decider_to_string id.decider;
            ra_executor_harness = id.harness;
            ra_executor_model = id.model;
            ra_mode = scope.ps_mode;
            ra_target_id = scope.ps_target_id;
            ra_release_tag = scope.ps_tag;
            ra_created_at = Gitx.now_ts ();
          } in
          match Db.claim_release_ack_in db record with
          | Ok row_id -> Ok (Some row_id)
          | Error `Replay ->
              cli_error Names.e_ack_replay
                (`Assoc [
                  ("session_id", json_str ap.ap_session_id);
                  ("turn_step", `Int ap.ap_turn_step);
                  ("preview_digest", json_str ap.ap_preview_digest);
                ])
                "Owner release ack (session_id, turn_step) was already consumed; re-preview and obtain a new owner confirmation."
                1
          | Error (`Db_err msg) ->
              cli_error Names.e_db_error (`Assoc [ ("detail", json_str msg) ])
                ("Failed to record release ack: " ^ msg) 1)

let rollback_release_ack_opt = function
  | None -> ()
  | Some row_id ->
      ignore
        (Store.with_repo_write_r (fun db _repo_id ->
             Db.rollback_release_ack_in db ~row_id;
             Ok ()))

let executor_json (id : Store.identity) =
  `Assoc [
    ("decider", json_str (Store.decider_to_string id.decider));
    ("harness", json_str id.harness);
    ("model", json_str id.model);
  ]

let ack_json (ap : Release.ack_proof) =
  `Assoc [
    ("session_id", json_str ap.ap_session_id);
    ("turn_step", `Int ap.ap_turn_step);
    ("preview_digest", json_str ap.ap_preview_digest);
  ]

let approver_of_auth = function
  | Release.Auto_land _ -> "policy:auto_land"
  | Release.Manual_human | Release.Chat_ack _ -> "human"

let auto_land_proof_json (p : Release.auto_land_proof) =
  `Assoc [
    ("policy_commit", json_str p.Release.al_policy_commit);
    ("ticket_id", match p.Release.al_ticket_id with Some tid -> `Int tid | None -> `Null);
  ]

let auth_verdict_fields ~(id : Store.identity) auth =
  let ack_v = match auth with Release.Chat_ack ap -> ack_json ap | _ -> `Null in
  let al_fields = match auth with
    | Release.Auto_land p -> [ ("auto_land", auto_land_proof_json p) ]
    | Release.Manual_human | Release.Chat_ack _ -> [] in
  [ ("approver", json_str (approver_of_auth auth));
    ("executor", executor_json id);
    ("ack", ack_v) ] @ al_fields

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

let parse_subject_and_body raw =
  match String.index_opt raw '\000' with
  | None -> (String.trim raw, "")
  | Some idx ->
      let subj = String.trim (String.sub raw 0 idx) in
      let body = String.trim (String.sub raw (idx + 1) (String.length raw - idx - 1)) in
      (subj, body)

let parse_git_ident_regexp raw =
  let name, email =
    String.split_on_char '\n' raw
    |> List.fold_left
         (fun (nm, em) line ->
           let s = String.trim line in
           if s = "" then (nm, em)
           else
             match String.index_opt s ' ' with
             | None -> (nm, em)
             | Some sp ->
                 let key = String.lowercase_ascii (String.sub s 0 sp) in
                 let v = String.trim (String.sub s (sp + 1) (String.length s - sp - 1)) in
                 if v = "" then (nm, em)
                 else if key = "user.name" then (Some v, em)
                 else if key = "user.email" then (nm, Some v)
                 else (nm, em))
         (None, None)
  in
  (Option.value name ~default:"bp3", Option.value email ~default:"bp3@local")

let commit_subject_and_body sha =
  let out, code = git_out [ "show"; "-s"; "--format=%s%x00%b"; sha ] in
  if code = 0 then parse_subject_and_body out else ("", "")

let commit_subject sha = fst (commit_subject_and_body sha)

let commits_since prev_tag source_tip =
  let range = match prev_tag with
    | Some t -> t ^ ".." ^ source_tip
    | None -> source_tip in
  let out, code = git_out [ "log"; "--no-merges"; "-n"; "30"; "--format=%s (%h)"; range ] in
  if code <> 0 || out = "" then []
  else String.split_on_char '\n' out |> List.map String.trim |> List.filter (fun s -> s <> "")

let stamp_failure path =
  cli_error Names.e_verify_failed (`Assoc ["stamp",json_str path])
    "Release commit differs from the deterministic status and version stamps" 1

(* Rebuild just the ancestor trees of changed blobs. An index cannot
   represent an empty subtree, even if that subtree was present in S. *)
let expected_stamp_tree ~root ~base_tree files =
  let run ~input args =
    match run_capture ~env:["GIT_NO_REPLACE_OBJECTS=1"] ~input ("git" :: "-C" :: root :: args) with
    | out,0 when Code_lookup_io.object_id out -> Ok out
    | _ -> stamp_failure "expected tree" in
  let read = Code_lookup_io.git ~env:(Unix.environment ()) ~run:Code_lookup_io.run_git ~cwd:root in
  let rec replace tree parts blob =
    match parts with
    | [] -> stamp_failure "path"
    | name::rest ->
        let* entries = read ~path:name ["ls-tree";"-z";tree] in
        let rows = String.split_on_char '\000' entries |> List.filter ((<>) "") in
        let named row = match String.index_opt row '\t' with
          | None -> false
          | Some i -> String.sub row (i+1) (String.length row-i-1) = name in
        match List.partition named rows with
        | [entry], others ->
            let* header =
              let meta = String.sub entry 0 (String.index entry '\t') in
              match String.split_on_char ' ' meta, rest with
              | [("100644"|"100755") as mode;"blob";_], [] -> Ok (mode ^ " blob " ^ blob)
              | ["040000";"tree";child], _::_ ->
                  let+ oid = replace child rest blob in "040000 tree " ^ oid
              | _ -> stamp_failure name in
            let input = String.concat "\000" ((header ^ "\t" ^ name)::others) ^ "\000" in
            run ~input ["mktree";"-z";"--missing"]
        | _ -> stamp_failure name in
  List.fold_left (fun acc (path,bytes) ->
    let* tree = acc in
    let* blob = run ~input:bytes ["hash-object";"-w";"--stdin"] in
    replace tree (String.split_on_char '/' path) blob) (Ok base_tree) files

let verify_stamp ~root ~base_tree ~parents ~files ~commit =
  let read = Code_lookup_io.git ~env:(Unix.environment ()) ~run:Code_lookup_io.run_git ~cwd:root in
  let* header = read ~path:commit ["cat-file";"commit";commit] in
  let rec parent_lines = function
    | [] | ""::_ -> []
    | line::rest when String.starts_with ~prefix:"parent " line ->
        String.sub line 7 (String.length line - 7) :: parent_lines rest
    | _::rest -> parent_lines rest in
  let* tree = expected_stamp_tree ~root ~base_tree files in
  match String.split_on_char '\n' header with
  | first::rest when first = "tree " ^ tree && parent_lines rest = parents -> Ok ()
  | _ -> stamp_failure "tree or parents"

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
        else
          let* mode =
            match git_out ["ls-tree";base_tree;"--";path] with
            | "",0 -> Ok "100644"
            | line,0 when String.starts_with ~prefix:"100755 blob " line -> Ok "100755"
            | line,0 when String.starts_with ~prefix:"100644 blob " line -> Ok "100644"
            | _ -> fail ("invalid mode " ^ path) in
          if run_status ~env (git [ "update-index"; "--add"; "--cacheinfo";
                                       mode ^ "," ^ blob ^ "," ^ path ]) <> 0 then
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
    else if out = "" then Ok (mb, [])
    else
      Ok (mb,
          String.split_on_char '\n' out
          |> List.map String.trim
          |> List.filter (fun s -> s <> ""))

type verify_mode =
  | Skip
  | Drift_gate
  | Trusted_cmd of string

let verify_merged_tree ~merged_tree ~parents ~drift ~verify_mode ~attempt ~(progress : progress) =
  let verify_err label detail guidance =
    cli_error Names.e_verify_failed
      (`Assoc [ ("drift_kind", json_str (Release.drift_kind_to_string drift));
                ("verify_mode", json_str label);
                ("detail", json_str detail) ])
      guidance 1 in
  let* (label, verify_label, cmd_opt) =
    match verify_mode with
    | Skip -> Ok ("skipped", "none", None)
    | Trusted_cmd raw_cmd ->
        let c = String.trim raw_cmd in
        if c = "" then
          verify_err "auto_gate" "trusted execution.gate command is empty"
            "Trusted target backpack.json#execution.gate is empty; target branch untouched."
        else Ok ("auto_gate", c, Some (`Shell c))
    | Drift_gate ->
        let mk_opt = git_show merged_tree "Makefile" in
        (match drift with
         | Release.None_drift -> Ok ("none", "none", None)
         | Release.Doc_only ->
             (match mk_opt with
              | Some mk when Release.makefile_has_target ~target:"lint" mk ->
                  Ok ("lint", "make lint", Some (`Make "lint"))
              | _ -> Ok ("skipped_no_gate", "none", None))
         | Release.Code ->
             (match Db.getenv_opt "BP3_RELEASE_VERIFY_CMD" with
              | Some c when String.trim c <> "" -> Ok ("custom", "custom", Some (`Shell c))
              | _ ->
                  (match mk_opt with
                   | Some mk when Release.makefile_has_target ~target:"check-full" mk ->
                       Ok ("full", "make check-full", Some (`Make "check-full"))
                   | _ -> Ok ("skipped_no_gate", "none", None)))) in
  match cmd_opt with
  | None -> Ok label
  | Some spec ->
      progress.pr_emit
        (Printf.sprintf "verify: running %s (drift=%s)..."
           label (Release.drift_kind_to_string drift));
      let tree_sha, tcode = git_out [ "rev-parse"; "--verify"; merged_tree ^ "^{tree}" ] in
      let* () =
        if tcode = 0 && tree_sha <> "" then Ok ()
        else verify_err label "failed to resolve verification tree"
               "Merged tree verification setup failed; target branch untouched." in
      let parent_args = List.concat_map (fun p -> [ "-p"; p ]) parents in
      let tmp_commit, ccode =
        git_out ~input:"bp3: ephemeral release verify" ("commit-tree" :: tree_sha :: parent_args) in
      let* () =
        if ccode = 0 && tmp_commit <> "" then Ok ()
        else verify_err label "failed to create ephemeral verification commit"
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
        else verify_err label werr "Failed to check out ephemeral verification worktree; target branch untouched." in
      let cleanup () =
        ignore (run_status [ "git"; "-C"; mr; "worktree"; "remove"; "--force"; ephem ]) in
      Fun.protect ~finally:cleanup (fun () ->
        let argv = match spec with
          | `Make tgt -> [ "make"; "-C"; ephem; tgt ]
          | `Shell c -> [ "sh"; "-c"; "cd \"$1\" && sh -c \"$2\""; "_"; ephem; c ] in
        let heartbeat =
          Option.map
            (fun iv ->
              (iv, fun elapsed ->
                let secs = max 1 (int_of_float (Float.round elapsed)) in
                progress.pr_emit
                  (Printf.sprintf "verify: %s still running, elapsed %ds" verify_label secs)))
            progress.pr_heartbeat_s in
        match
          Gitx.run_argv_select
            ~overrides:[ ("BP3_ROOT", ephem) ]
            ~stderr_mode:`Merge
            ~cap_mode:`Unbounded
            ?heartbeat
            argv
        with
        | `Ok (0, _, _) -> Ok label
        | `Ok (_code, out, _) ->
            verify_err label (String.trim out) "Merged tree failed verification gate; target branch untouched."
        | `Timeout ->
            verify_err label "verification command timed out"
              "Merged tree failed verification gate; target branch untouched."
        | `Overflow max_b ->
            verify_err label (Printf.sprintf "verification output exceeded %d bytes" max_b)
              "Merged tree failed verification gate; target branch untouched."
        | `Io_err m | `Spawn_error m ->
            verify_err label m "Merged tree failed verification gate; target branch untouched."
        | `Signaled s ->
            verify_err label (Printf.sprintf "verification killed by signal %d" s)
              "Merged tree failed verification gate; target branch untouched."
        | `Stopped s ->
            verify_err label (Printf.sprintf "verification stopped by signal %d" s)
              "Merged tree failed verification gate; target branch untouched.")

let prepare_merge_and_verify ~quest ~target ~source_label ~source_tip ~target_tip
    ~ff_only ~dry_run ~verify_mode ~attempt ~progress =
  if is_ancestor target_tip source_tip then
    let* verified =
      match dry_run, verify_mode with
      | false, Trusted_cmd _ ->
          verify_merged_tree ~merged_tree:source_tip ~parents:[ source_tip ]
            ~drift:Release.None_drift ~verify_mode ~attempt ~progress
      | _ -> Ok "none" in
    Ok ("fast_forward", Release.None_drift, source_tip, [ source_tip ], verified)
  else
    let* () =
      if ff_only then
        cli_error Names.e_not_fast_forward
          (`Assoc [ ("target", json_str target); ("target_tip", json_str target_tip);
                    ("source_tip", json_str source_tip) ])
          (Printf.sprintf
             "Target branch %s moved ahead of %s (--ff-only). Rebase onto %s, re-verify, and retry."
             target source_label target) 1
      else Ok () in
    match git_merge_tree ~ours:target_tip ~theirs:source_tip with
    | Error (`Conflict cs) ->
        cli_error Names.e_merge_conflict
          (`Assoc [ ("target", json_str target); ("target_tip", json_str target_tip);
                    ("source_tip", json_str source_tip);
                    ("conflicts", `List (List.map json_str cs)) ])
          (Printf.sprintf
             "In-memory merge of %s into %s conflicted; resolve conflicts and retry."
             source_label target) 1
    | Error (`Git_error detail) ->
        cli_error Names.e_stale_world
          (`Assoc [ ("target", json_str target); ("detail", json_str detail) ])
          "git merge-tree failed while preparing CAS merge." 1
    | Ok merged_tree ->
        let d =
          match git_drifted_files ~source_tip ~target_tip with
          | Ok (mb, drifted) ->
              let blob_pair path = (git_show mb path, git_show target_tip path) in
              Release.classify_drift ~quest ~repo_mode:(repo_mode ()) ~blob_pair drifted
          | Error () -> Release.Code in
        let* verified =
          if dry_run then
            Ok (match verify_mode with Skip -> "skipped" | Drift_gate | Trusted_cmd _ -> "none")
          else if verify_mode = Skip then begin
            progress.pr_emit
              (Printf.sprintf "verify: skipped (--skip-verify, drift=%s)"
                 (Release.drift_kind_to_string d));
            Ok "skipped"
          end else
            verify_merged_tree ~merged_tree ~parents:[ target_tip; source_tip ]
              ~drift:d ~verify_mode ~attempt ~progress in
        Ok ("merge", d, merged_tree, [ target_tip; source_tip ], verified)

let plumbing_mktag ~commit ~tag ~message =
  let name, email =
    let out, c = git_out [ "config"; "--get-regexp"; "^user\\.(name|email)$" ] in
    if c = 0 then parse_git_ident_regexp out else ("bp3", "bp3@local") in
  let epoch = int_of_float (Clock.time ()) in
  let payload =
    Printf.sprintf "object %s\ntype commit\ntag %s\ntagger %s <%s> %d +0000\n\n%s"
      commit tag name email epoch message in
  let out, err_s, code = run_capture_both ~input:payload (git [ "mktag" ]) in
  if code <> 0 || out = "" then
    cli_error Names.e_stale_world (`Assoc [ ("tag", json_str tag); ("detail", json_str err_s) ])
      "Failed to create annotated tag object via git mktag." 1
  else Ok out

let try_atomic_cas_update ~source ~target ~new_tip ~old_target_tip ~tag_opt ~tag_obj_opt =
  !Gitx.write_guard ();
  let buf = Buffer.create 256 in
  Buffer.add_string buf "start\n";
  Option.iter (fun (refname, sha) ->
    Printf.bprintf buf "verify %s %s\n" refname sha) source;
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
    ~release_kind ~reason ~skip_verify ~id ~auth =
  let auth_extra =
    [ ("approver", json_str (approver_of_auth auth)); ("executor", executor_json id) ]
    @ (if skip_verify then [ ("skip_verify", `Bool true) ] else [])
    @ (match auth with
       | Release.Manual_human -> []
       | Release.Chat_ack ap -> [ ("ack", ack_json ap) ]
       | Release.Auto_land p -> [ ("auto_land", auto_land_proof_json p) ]) in
  let event =
    Store.mk_event ~edge:"promote" ~from:from_st ~to_:"landed" ~cycle:1
      ~commit:(Some commit) ~verdict:None ~reason ~id
      ~extra:([ ("tag", opt_json tag);
                ("bump", json_str bump_str);
                ("target", json_str target);
                ("release_kind", json_str release_kind) ] @ auth_extra) () in
  let+ _ =
    Store.promote_quest_r ~slug:quest ~landed_at:event.Store_db.ne_ts
      ?release_tag:tag ~event () in
  ()

let push_and_create_gh_release ~remote ~target ~tag ~repo ~title ~body ~commit ~(progress : progress) =
  progress.pr_emit (Printf.sprintf "publish: pushing %s and %s to %s..." target tag remote);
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
  progress.pr_emit (Printf.sprintf "publish: creating GitHub release %s on %s..." tag repo);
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
            "branch_deleted"; "ready_to_release"; "preview_digest"; "approver"; "dry_run" ]
        else
          [ "mode"; "quest"; "lifecycle"; "lifecycle_source";
            "target"; "strategy"; "drift_kind";
            "verified_merged"; "attempts"; "declared_bump"; "bump"; "previous_tag"; "tag";
            "commit"; "release_kind"; "repo"; "release_url";
            "installed_prefix"; "deploy_status"; "released_desks"; "kept_desks";
            "branch_deleted"; "ready_to_release"; "preview_digest"; "approver"; "dry_run" ] in
      let proof_keys = if List.mem_assoc "reviewed_pass" fs then
        ["target_ref";"target_tip";"graph_digest";"reviewed_pass";"stamp_plan"] else [] in
      List.iter (fun k -> Printf.printf "%-18s %s\n" k (get k)) (base_keys @ proof_keys);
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

let load_manifest_at_ref rev =
  match git_show rev Layout.manifest_file with
  | None -> Ok None
  | Some raw ->
      (match Backpack.parse raw with
       | Ok cfg -> Ok (Some cfg)
       | Error detail ->
           cli_error Names.e_invalid_config
             (`Assoc [("file", json_str Layout.manifest_file);
                      ("ref", json_str rev);
                      ("detail", json_str detail)])
             ("Invalid " ^ Layout.manifest_file ^ " at " ^ rev ^ ": " ^ detail) 1)

let validate_ticket_pre_cas ~repo_name ~require_auto_land tid : (Ticket_store.ticket, cli_err) result =
  let db_path = Db.resolve_path () in
  if db_path <> ":memory:" && not (Sys.file_exists db_path) then
    cli_not_found "ticket" (string_of_int tid)
  else
    match Ticket_store.read tid with
    | exception Db.Error (code, v) ->
        let err = Yojson.Safe.Util.member "error" v in
        let ecode = Util.get_str err "code" Names.e_db_error in
        let facts = match Yojson.Safe.Util.member "facts" err with `Null -> `Assoc [] | f -> f in
        let guidance = Util.get_str err "guidance" "Failed to read ticket." in
        cli_error ecode facts guidance code
    | t ->
        if t.Ticket_store.to_repo <> repo_name then
          cli_error Names.e_illegal_edge
            (`Assoc [ ("ticket", `Int tid);
                      ("ticket_repo", json_str t.Ticket_store.to_repo);
                      ("repo", json_str repo_name) ])
            (Printf.sprintf "Ticket #%d targets repo %s, not %s." tid t.Ticket_store.to_repo repo_name) 1
        else if t.Ticket_store.status <> "open" && t.Ticket_store.status <> "claimed" then
          cli_error Names.e_illegal_edge
            (`Assoc [ ("ticket", `Int tid); ("status", json_str t.Ticket_store.status) ])
            (Printf.sprintf "Ticket #%d is already %s and cannot be released." tid t.Ticket_store.status) 1
        else if require_auto_land && not t.Ticket_store.auto_land then
          cli_error Names.e_auto_land_ineligible
            (`Assoc [ ("ticket", `Int tid);
                      ("reasons", `List [ json_str "work_item_not_opted_in" ]) ])
            (Printf.sprintf "Ticket #%d is not opted into auto_land." tid) 1
        else Ok t

let quest_raw_has_high_blast_node = function
  | None -> false
  | Some raw ->
      (match Quest_spec.parse_string raw with
       | Ok spec ->
           List.exists (fun (n : Quest_spec.node_spec) -> n.lane = "high-blast-radius") spec.chapters.ch_nodes
       | Error _ ->
           (try
              match Yojson.Safe.from_string raw with
              | `Assoc _ as j ->
                  (match Yojson.Safe.Util.(j |> member "chapters" |> member "nodes") with
                   | `List ns ->
                       List.exists (fun n -> Util.get_str n "lane" "" = "high-blast-radius") ns
                   | _ -> true)
              | _ -> true
            with Yojson.Json_error _ -> true))

let git_candidate_changed_paths ~target_tip ~source_tip =
  let mb, mb_code = git_out [ "merge-base"; target_tip; source_tip ] in
  if mb_code <> 0 || mb = "" then Error "merge_base_failed"
  else
    let out, dcode = git_out [ "diff"; "--name-only"; mb ^ ".." ^ source_tip ] in
    if dcode <> 0 then Error "diff_failed"
    else
      let paths =
        if out = "" then []
        else
          String.split_on_char '\n' out
          |> List.map String.trim
          |> List.filter (fun s -> s <> "") in
      Ok (mb, paths)

let evaluate_auto_land_at_target ~(opts : opts) ~mode ~target_tip ~source_tip
    ~target_manifest_opt ~ticket_opt ~declared_bump ~explicit_bump ~bump ~blockers =
  let policy_auto_land =
    Option.bind target_manifest_opt (fun (c : Backpack.t) -> c.Backpack.release_auto_land) in
  let gate_cmd_opt =
    match Option.bind target_manifest_opt (fun (c : Backpack.t) -> c.Backpack.execution_gate) with
    | Some s ->
        let t = String.trim s in
        if t = "" then None else Some t
    | None -> None in
  let target_repo_lc =
    Option.map (fun (c : Backpack.t) -> c.Backpack.lifecycle) target_manifest_opt in
  let al_mode = if mode = "quest" then Release.Quest_mode else Release.Commit_mode in
  let target_q_raw =
    Option.bind opts.quest (fun q -> git_show target_tip (Store.quest_json_path q)) in
  let source_q_raw =
    Option.bind opts.quest (fun q -> git_show source_tip (Store.quest_json_path q)) in
  let al_lifecycle =
    match opts.quest with
    | Some q ->
        let quest_lc =
          Option.bind target_q_raw (fun raw ->
            Option.bind (Release.parse_quest_json raw).Release.lifecycle Backpack.lifecycle_of_string) in
        let map_lcs = Brief.enclosing_maps_at_commit ~commit:target_tip ~quest:q in
        (match Quest_spec.resolve_lifecycle ~quest_lc ~map_lcs ~repo_lc:target_repo_lc with
         | Ok (Some (lc, _)) -> Some lc
         | Ok None | Error _ -> None)
    | None -> target_repo_lc in
  let al_declared_bump, al_effective_bump =
    match opts.quest with
    | Some _ ->
        let decl =
          match Option.bind target_q_raw (fun raw ->
                  Option.bind (Release.parse_quest_json raw).Release.bump Release.parse_bump) with
          | Some b -> b
          | None -> declared_bump in
        let eff =
          fst (Release.resolve_bump
                 ~lifecycle:(Option.map (fun lc -> (lc, Quest_spec.Repo_src)) al_lifecycle)
                 ~declared_bump:decl ~explicit_bump) in
        (decl, eff)
    | None -> (declared_bump, bump) in
  let work_item_opted_in =
    match opts.quest with
    | Some _ -> Option.bind target_q_raw Release.parse_quest_auto_land = Some true
    | None -> (match ticket_opt with Some t -> t.Ticket_store.auto_land | None -> false) in
  let has_high_blast_node =
    match opts.quest with
    | Some _ ->
        quest_raw_has_high_blast_node target_q_raw
        || quest_raw_has_high_blast_node source_q_raw
    | None -> false in
  let env_skip_deploy =
    Db.getenv_opt "BP3_RELEASE_NO_DEPLOY" = Some "1"
    || Db.getenv_opt "BP3_RELEASE_NO_INSTALL" = Some "1" in
  let beta_deploy_requires_human =
    not opts.no_install && not env_skip_deploy && al_lifecycle = Some Backpack.Beta
    && (match target_manifest_opt with
        | Some { Backpack.deployment = Some dm; _ } ->
            List.exists (fun (dt : Backpack.deploy_target) ->
              dt.dt_trigger = Backpack.On_release && dt.dt_requires_human_in_beta_prod)
              dm.dm_targets
        | _ -> false) in
  let blocker_paths = List.map (fun b -> b.wb_path) blockers in
  let check =
    match git_candidate_changed_paths ~target_tip ~source_tip with
    | Error reason ->
        let base =
          Release.evaluate_auto_land
            ~policy_auto_land ~lifecycle:al_lifecycle ~mode:al_mode
            ~declared_bump:al_declared_bump ~effective_bump:al_effective_bump
            ~work_item_opted_in ~changed_paths:[]
            ~context_protected_changed:false ~quest_header_changed:false
            ~has_high_blast_node ~worktree_blockers:blocker_paths
            ~beta_deploy_requires_human ~gate_cmd_present:(gate_cmd_opt <> None) in
        { Release.al_eligible = false; al_reasons = reason :: base.Release.al_reasons }
    | Ok (mb, changed_paths) ->
        let context_protected_changed =
          List.mem Layout.repo_context_file changed_paths
          && Context_spec.context_diff_violations
               ~before_json:(git_show mb Layout.repo_context_file)
               ~after_json:(git_show source_tip Layout.repo_context_file) <> Ok () in
        let quest_header_changed =
          match opts.quest with
          | None -> false
          | Some q ->
              let qpath = Store.quest_json_path q in
              List.mem qpath changed_paths
              && Quest_spec.json_diff_violations ~quest:q ~self_node:""
                   ~node_state_of:(fun _ -> Some "todo")
                   ~before_json:(git_show mb qpath)
                   ~after_json:source_q_raw <> Ok () in
        Release.evaluate_auto_land
          ~policy_auto_land ~lifecycle:al_lifecycle ~mode:al_mode
          ~declared_bump:al_declared_bump ~effective_bump:al_effective_bump
          ~work_item_opted_in ~changed_paths
          ~context_protected_changed ~quest_header_changed
          ~has_high_blast_node ~worktree_blockers:blocker_paths
          ~beta_deploy_requires_human ~gate_cmd_present:(gate_cmd_opt <> None) in
  (check, gate_cmd_opt)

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
  let progress = mk_progress ~dry_run:false ~force:opts.progress () in
  let* url =
    push_and_create_gh_release ~remote:opts.remote ~target ~tag ~repo:gh_repo
      ~title ~body ~commit ~progress in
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

let run_result ~guard ?on_map ?on_release_deploy (opts:opts) id : (int, cli_err) result =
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
      if not opts.dry_run && not opts.auto && not id.decider_human && opts.ack_session = None then
        cli_error Names.e_human_required (`Assoc [ ("mode", json_str mode) ])
          "Releasing requires BP3_DECIDER=human, verified chat-LGTM flags (--ack-session, --ack-step, --preview-digest), or --auto; use --dry-run to preview." 1
      else Ok () in
    let* () = if opts.dry_run then Ok () else precheck_ack_replay_opts opts in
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

    let check tips = guard ~root:(current_root ()) ~quests:(Option.to_list opts.quest) ~tips ~target in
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

    let repo_name = repo_slug_of manifest_opt in
    let target_id = Option.value opts.quest ~default:source_tip in
    let source_label =
      match opts.quest with Some q -> Layout.work_branch q | None -> "source commit" in
    let source_commit_ts = commit_epoch source_tip in
    let progress =
      mk_progress ~dry_run:opts.dry_run ~force:opts.progress
        ~heartbeat_s:(resolve_heartbeat_s ()) () in
    let max_attempts = 3 in
    let rec try_release attempt =
      let* target_tip =
        match ref_tip target_ref with
        | Some s -> Ok s
        | None -> cli_not_found "branch" target in
      let* () = check [source_tip;target_tip] in
      let* target_manifest_opt = load_manifest_at_ref target_tip in
      let trusted_repo_name =
        match target_manifest_opt with
        | Some cfg -> cfg.Backpack.repo
        | None -> repo_name in
      let* ticket_opt =
        match opts.ticket with
        | None -> Ok None
        | Some tid ->
            let+ t = validate_ticket_pre_cas ~repo_name:trusted_repo_name ~require_auto_land:false tid in
            Some t in
      let target_wts = worktrees_on_branch target_ref in
      let blockers = collect_worktree_blockers (current_root () :: target_wts) in
      let (al_check, gate_cmd_opt) =
        evaluate_auto_land_at_target ~opts ~mode ~target_tip ~source_tip
          ~target_manifest_opt ~ticket_opt ~declared_bump ~explicit_bump ~bump ~blockers in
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
      let scope = {
        Release.ps_repo = repo_name;
        ps_mode = mode;
        ps_target_id = target_id;
        ps_source_sha = source_tip;
        ps_target_branch = target;
        ps_target_base_sha = target_tip;
        ps_tag = tag_opt;
        ps_no_gh = opts.no_gh;
        ps_no_deploy = opts.no_install;
        ps_remote = opts.remote;
        ps_skip_verify = opts.skip_verify;
        ps_ticket_id = opts.ticket;
      } in
      let preview_digest = Release.preview_digest_of_scope scope in
      let* auth =
        if opts.dry_run then Ok Release.Manual_human
        else if opts.auto then
          if al_check.Release.al_eligible then
            Ok (Release.Auto_land {
              Release.al_policy_commit = target_tip;
              al_ticket_id = opts.ticket;
            })
          else
            cli_error Names.e_auto_land_ineligible
              (`Assoc [
                ("mode", json_str mode);
                ("target", json_str target);
                ("policy_commit", json_str target_tip);
                ("reasons", `List (List.map json_str al_check.Release.al_reasons));
              ])
              ("Auto-land refused (" ^ String.concat ", " al_check.Release.al_reasons
               ^ "); preview with --dry-run and obtain explicit owner approval.") 1
        else
          let* () = check_worktree_blockers blockers in
          validate_release_auth ~opts ~id ~scope ~computed_digest:preview_digest ~source_commit_ts in
      let verify_mode =
        if opts.skip_verify then Skip
        else if opts.auto then
          match gate_cmd_opt with
          | Some cmd -> Trusted_cmd cmd
          | None -> Drift_gate
        else Drift_gate in

      let* (strategy, drift, base_tree, parents, verified_merged) =
        prepare_merge_and_verify ~quest:opts.quest ~target ~source_label
          ~source_tip ~target_tip ~ff_only:opts.ff_only ~dry_run:opts.dry_run
          ~verify_mode ~attempt ~progress in

      let commits = commits_since prev_tag source_tip in
      let breaking, clamped = Release.breaking_flags ~declared_bump ~bump ~clamp_warn in
      let notes =
        let base_notes =
          match opts.quest, meta_opt with
          | Some q, Some meta ->
              let quest_path =
                Option.value quest_path_opt ~default:(Store.quest_json_path q) in
              Release.render_what_changed_for ~breaking ~clamped ~quest_path ~quest:q
                ~tag:(Option.value tag_opt ~default:q) ~prev_tag ~meta
                ~nodes:node_summaries ~commit_subjects:commits ()
          | _ ->
              let subject, body = commit_subject_and_body source_tip in
              Release.render_commit_what_changed ~sha:source_tip
                ~subject ~body
                ~tag:(Option.value tag_opt ~default:(Release.short_sha source_tip))
                ~prev_tag ~commit_subjects:commits in
        let with_skip =
          if opts.skip_verify && verified_merged = "skipped" then
            Release.append_skip_verify_note ~reason:(Option.value opts.reason ~default:"") base_notes
          else base_notes in
        match opts.dry_run, auth, opts.ticket with
        | false, Release.Auto_land p, _ ->
            Release.append_approver_trailers ~approver:"policy:auto_land"
              ?ticket_id:p.Release.al_ticket_id with_skip
        | false, (Release.Manual_human | Release.Chat_ack _), Some tid ->
            Release.append_approver_trailers ~approver:"human" ~ticket_id:tid with_skip
        | _ -> with_skip in
      let skip_verify_fields =
        if opts.skip_verify then [ ("skip_verify", `Bool true) ] else [] in
      let ticket_id_fields =
        match opts.ticket with
        | Some tid -> [ ("ticket_id", `Int tid) ]
        | None -> [] in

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
          match opts.quest, opts.ticket with
          | Some q, _ ->
              let treasons = ticket_close_reason ~label:q ~tag_opt ~commit:source_tip in
              close_tickets_fields ~dry_run:true ~reason:treasons ~ids:closes_tickets
          | None, Some tid ->
              let treasons =
                ticket_close_reason ~label:(Printf.sprintf "ticket #%d" tid) ~tag_opt ~commit:source_tip in
              close_tickets_fields ~dry_run:true ~reason:treasons ~ids:[ tid ]
          | None, None -> ([], []) in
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
          ("ready_to_release", `Bool (blockers = []));
          ("worktree_blockers", `List (List.map worktree_blocker_to_json blockers));
          ("auto_land", Release.auto_land_check_to_json al_check);
          ("preview_digest", json_str preview_digest);
          ("dry_run", `Bool true);
          ("notes", json_str notes.Release.body);
        ] @ ticket_id_fields
          @ skip_verify_fields
          @ ticket_fields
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

        let* () = check [new_tip] in
        let* ack_row_id = claim_release_ack_r ~scope ~id auth in

        progress.pr_emit
          (match tag_opt with
           | Some t -> Printf.sprintf "cas: updating %s and tagging %s..." target t
           | None -> Printf.sprintf "cas: updating %s..." target);
        match try_atomic_cas_update ~source:None ~target ~new_tip ~old_target_tip:target_tip ~tag_opt ~tag_obj_opt with
        | Error err_s ->
            rollback_release_ack_opt ack_row_id;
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
                           ~release_kind ~reason ~skip_verify:opts.skip_verify ~id ~auth with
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
              match opts.quest, opts.ticket with
              | Some q, _ ->
                  let treasons = ticket_close_reason ~label:q ~tag_opt ~commit:new_tip in
                  close_tickets_fields ~dry_run:false ~reason:treasons ~ids:closes_tickets
              | None, Some tid ->
                  let treasons =
                    ticket_close_reason ~label:(Printf.sprintf "ticket #%d" tid) ~tag_opt ~commit:new_tip in
                  close_tickets_fields ~dry_run:false ~reason:treasons ~ids:[ tid ]
              | None, None -> ([], []) in
            let* release_url =
              match tag_opt, gh_repo with
              | Some t, Some r ->
                  push_and_create_gh_release ~remote:opts.remote ~target ~tag:t ~repo:r
                    ~title:notes.Release.title ~body:notes.Release.body ~commit:new_tip
                    ~progress
              | _ -> Ok None in
            let (released_desks, kept_desks, branch_deleted, warnings) =
              match opts.quest with
              | Some q -> Worktree.cleanup_quest ~quest:q ~target ~source_tip:new_tip ~dry_run:false
              | None -> ([], [], false, []) in
            let decider = Store.decider_to_string id.decider in
            let* (installed_prefix, pd) =
              run_post_tag_deploy ?on_release_deploy ~opts ~target_wts ~tag_opt
                ~next_ver ~new_tip ~decider ~progress () in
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
                ("preview_digest", json_str preview_digest);
              ] @ auth_verdict_fields ~id auth @ [
                ("dry_run", `Bool false);
                ("notes", json_str notes.Release.body);
              ] @ ticket_id_fields
                @ skip_verify_fields
                @ ticket_fields
                @ cleanup_fields ~extra_warnings:(clamp_warnings @ ticket_warnings) released_desks kept_desks branch_deleted warnings) in
              emit_verdict ~fmt:opts.fmt v;
              Ok 0
            end
      end in
    try_release 1

let run ~fence ~guard ?on_map ?on_release_deploy argv id =
  let execute opts () = run_result ~guard ?on_map ?on_release_deploy opts id in
  unwrap_cli_result (
    let* opts = parse_args argv in
    if opts.help || opts.dry_run || opts.publish_only then execute opts ()
    else fence ~root:(current_root ()) (execute opts))
