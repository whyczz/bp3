(* map_release_io — atomic CAS promotion & semver release for `bp3 release --map <slug>`
   (quest-maps map.3, Ticket #15). Lives in bp3_map (one-way dep on bp3_quest) to avoid
   circular dune dependencies while reusing Release and Release_io plumbing directly. *)

open Gitx
open Store
open Syntax.Result_syntax

let map_release_commit_msg ~slug ~tag_opt ~body_summary =
  let subj =
    match tag_opt with
    | Some t -> Printf.sprintf "chore(release): %s (map %s)" t slug
    | None -> Printf.sprintf "chore(promote): map %s" slug in
  Printf.sprintf "%s\n\n%s\n" subj body_summary

let quest_bump_at ~source_tip q =
  let raw_opt =
    match git_show source_tip (Store.quest_json_path q) with
    | Some raw -> (Release.parse_quest_json raw).Release.bump
    | None -> None in
  match raw_opt with
  | None -> Ok None
  | Some b_str ->
      (match Release.parse_bump b_str with
       | Some b -> Ok (Some b)
       | None ->
           cli_error Names.e_bump_missing
             (`Assoc [ ("quest", json_str q); ("bump", json_str b_str) ])
             ("Invalid bump in " ^ q ^ ": " ^ b_str ^ "; pass --bump major|minor|patch|none.") 1)

let map_desk_dirs ~slug map_ref =
  let wts =
    Release_io.worktrees_on_branch map_ref
    |> List.filter (fun p -> Sys.file_exists p && Sys.is_directory p) in
  let default_desk = Layout.map_desk_dir (Worktree.repo_desks_dir ()) slug in
  if Sys.file_exists default_desk && Sys.is_directory default_desk
     && not (List.mem default_desk wts) then
    default_desk :: wts
  else wts

let run ?on_release_deploy (opts : Release_io.opts) id : (int, cli_err) result =
  let* slug = match opts.map with Some s -> Ok s | None -> cli_usage "--map needs a map slug" in
  let* () = check_slug_r slug in
  let* () =
    if not opts.dry_run && not id.decider_human && opts.ack_session = None then
      cli_error Names.e_human_required
        (`Assoc [ ("mode", json_str "map"); ("map", json_str slug) ])
        "Releasing a map requires BP3_DECIDER=human or verified chat-LGTM flags (--ack-session, --ack-step, --preview-digest); use --dry-run to preview." 1
    else Ok () in
  let* () = if opts.dry_run then Ok () else Release_io.precheck_ack_replay_opts opts in

  let* manifest_opt = Release_io.load_manifest () in
  let manifest_target =
    match manifest_opt with Some cfg -> cfg.Backpack.release_target | None -> None in
  let* target = Release_io.detect_target_branch (Release_io.first_some opts.target manifest_target) in
  let target_ref = "refs/heads/" ^ target in
  let map_branch = Layout.map_branch slug in
  let map_ref = "refs/heads/" ^ map_branch in

  let* source_tip =
    match ref_tip map_ref with
    | Some s -> Ok s
    | None -> cli_not_found "branch" map_branch in

  let map_wts = map_desk_dirs ~slug map_ref in
  let* () =
    if opts.dry_run then Ok ()
    else
      Release_io.check_worktree_blockers
        (Release_io.collect_worktree_blockers (current_root () :: map_wts)) in

  let root = current_root () in
  let lm = Quest_map_io.load_map_from_ref ~root ~slug (Some map_branch) in
  let facts = Quest_map_io.collect_facts ~root ~spec:lm.lm_spec ~map_branch:(Some map_branch) in
  let ev = Quest_map.evaluate lm.lm_spec facts in

  let* () =
    match ev.ev_spec.status with
    | Quest_map.Map_canceled | Quest_map.Map_landed as st ->
        Map_store.illegal_map_edge_r ~slug ~status:st ~edge:"promote"
    | Quest_map.Map_proposed | Quest_map.Map_active -> Ok () in

  let promoted = ev.ev_landed_in_map in
  let* () =
    if promoted = [] then
      cli_error Names.e_not_ready
        (`Assoc [ ("map", json_str slug); ("branch", json_str map_branch) ])
        ("No landed_in_map quests ready to release on " ^ map_branch ^ ".") 1
    else Ok () in

  let unfinished =
    List.filter_map (fun (lq : Quest_map.live_quest) ->
      match lq.lq_status with
      | Quest_map.Landed | Landed_in_map | Icebox | Canceled -> None
      | _ -> Some lq.lq_spec.q_slug) ev.ev_quests in
  let* () =
    if unfinished <> [] then
      cli_error Names.e_map_incomplete
        (`Assoc [ ("map", json_str slug);
                  ("unfinished", `List (List.map json_str unfinished));
                  ("landed_in_map", `List (List.map json_str promoted)) ])
        ("Map " ^ slug ^ " has unfinished quests (" ^ String.concat ", " unfinished
         ^ "); finish or cancel them before releasing the map.") 1
    else Ok () in

  let effective_lifecycle =
    match lm.lm_spec.Quest_map.lifecycle with
    | Some lc -> Some (lc, Quest_spec.Map_src)
    | None ->
        (match manifest_opt with
         | Some cfg -> Some (cfg.Backpack.lifecycle, Quest_spec.Repo_src)
         | None -> None) in
  let* bump_opts =
    List.fold_right (fun q acc ->
      let* b = quest_bump_at ~source_tip q in
      let+ bs = acc in
      b :: bs) promoted (Ok []) in
  let bumps = List.filter_map Fun.id bump_opts in
  let declared_bump = Release.max_bump ~default:Release.Minor bumps in
  let* explicit_bump =
    match opts.bump with
    | Some b_str ->
        (match Release.parse_bump b_str with
         | Some b -> Ok (Some b)
         | None -> cli_usage ("invalid --bump: " ^ b_str ^ " (expected major|minor|patch|none)"))
    | None -> Ok None in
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

  let promoted_summaries =
    List.filter_map (fun (q : Quest_map.map_quest_spec) ->
      if List.mem q.q_slug promoted then
        Some { Release.mq_slug = q.q_slug; mq_label = q.q_label; mq_summary = q.q_summary }
      else None) lm.lm_spec.quests in

  let map_status_after = Quest_map.map_status_to_string Quest_map.Map_landed in
  let repo_name = Release_io.repo_slug_of manifest_opt in
  let source_commit_ts = Release_io.commit_epoch source_tip in

  let max_attempts = 3 in
  let rec try_release attempt =
    let* target_tip =
      match ref_tip target_ref with
      | Some s -> Ok s
      | None -> cli_not_found "branch" target in
    let target_wts = Release_io.worktrees_on_branch target_ref in
    let blockers =
      Release_io.collect_worktree_blockers (current_root () :: target_wts @ map_wts) in
    let prev_sv = Release.latest_semver_tag (Release_io.list_v_tags ()) in
    let prev_tag = Option.map Release.format_tag prev_sv in
    let next_sv = Release.next_semver prev_sv bump in
    let next_ver = Option.map Release.format_semver next_sv in
    let tag_opt = Option.map Release.format_tag next_sv in
    let gh_repo =
      if opts.no_gh || tag_opt = None then None
      else match Release.classify_remote (Release_io.remote_url opts.remote) with
        | Release.GitHub r -> Some r
        | Release.Local_tag -> None in
    let release_kind =
      match tag_opt, gh_repo with
      | None, _ -> "none"
      | Some _, Some _ -> "github"
      | Some _, None -> "git_tag" in
    let scope = {
      Release.ps_repo = repo_name;
      ps_mode = "map";
      ps_target_id = slug;
      ps_source_sha = source_tip;
      ps_target_branch = target;
      ps_target_base_sha = target_tip;
      ps_tag = tag_opt;
      ps_no_gh = opts.no_gh;
      ps_no_deploy = opts.no_install;
      ps_remote = opts.remote;
    } in
    let preview_digest = Release.preview_digest_of_scope scope in
    let* () =
      if opts.dry_run then Ok ()
      else Release_io.check_worktree_blockers blockers in
    let* auth =
      if opts.dry_run then Ok Release.Manual_human
      else
        Release_io.validate_release_auth ~opts ~id ~scope
          ~computed_digest:preview_digest ~source_commit_ts in

    let* (strategy, drift, base_tree, parents, verified_merged) =
      if is_ancestor target_tip source_tip then
        Ok ("fast_forward", Release.None_drift, source_tip, [ source_tip ], "none")
      else
        let* () =
          if opts.ff_only then
            cli_error Names.e_not_fast_forward
              (`Assoc [ ("target", json_str target); ("target_tip", json_str target_tip);
                        ("source_tip", json_str source_tip) ])
              ("Target branch " ^ target ^ " moved ahead of " ^ map_branch ^ " (--ff-only).") 1
          else Ok () in
        match Release_io.git_merge_tree ~ours:target_tip ~theirs:source_tip with
        | Error (`Conflict cs) ->
            cli_error Names.e_merge_conflict
              (`Assoc [ ("target", json_str target); ("target_tip", json_str target_tip);
                        ("source_tip", json_str source_tip);
                        ("conflicts", `List (List.map json_str cs)) ])
              ("In-memory merge of " ^ map_branch ^ " into " ^ target ^ " conflicted; resolve conflicts and retry.") 1
        | Error (`Git_error detail) ->
            cli_error Names.e_stale_world
              (`Assoc [ ("target", json_str target); ("detail", json_str detail) ])
              "git merge-tree failed while preparing map CAS merge." 1
        | Ok merged_tree ->
            let d = match Release_io.git_drifted_files ~source_tip ~target_tip with
              | Ok drifted ->
                  Release.classify_drift ~quest:None ~repo_mode:(repo_mode ())
                    ~blob_pair:(fun _ -> (None, None)) drifted
              | Error () -> Release.Code in
            let* verified =
              if opts.dry_run then Ok "none"
              else Release_io.verify_merged_tree ~merged_tree ~parents:[ target_tip; source_tip ] ~drift:d ~attempt in
            Ok ("merge", d, merged_tree, [ target_tip; source_tip ], verified) in

    let commits = Release_io.commits_since prev_tag source_tip in
    let notes =
      Release.render_map_what_changed
        ~map_id:slug ~map_title:lm.lm_spec.title ~map_tldr:lm.lm_spec.tldr
        ~map_path:lm.lm_path
        ~tag:(Option.value tag_opt ~default:slug) ~prev_tag
        ~promoted:promoted_summaries ~commit_subjects:commits in

    (* Read each promoted quest's quest.json at base_tree once per try_release pass
       for both pre-CAS closes_tickets validation/rollup and status rewriting. *)
    let promoted_qjs =
      List.map (fun q ->
        let path = Store.quest_json_path q in
        (q, path, git_show base_tree path)) promoted in
    let* map_closes_tickets =
      List.fold_left (fun acc (q, path, raw_opt) ->
        let* ids_acc = acc in
        match raw_opt with
        | None -> Ok ids_acc
        | Some raw ->
            (match (Release.parse_quest_json raw).Release.closes_tickets with
             | Ok ids -> Ok (ids_acc @ ids)
             | Error errs ->
                 cli_error Names.e_invalid_spec
                   (`Assoc [ ("map", json_str slug); ("quest", json_str q);
                             ("file", json_str path);
                             ("errors", `List (List.map json_str errs)) ])
                   ("Invalid closes_tickets in " ^ path ^ ": " ^ String.concat "; " errs) 1))
        (Ok []) promoted_qjs in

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
      let treasons = Release_io.ticket_close_reason ~label:("map " ^ slug) ~tag_opt ~commit:source_tip in
      let (ticket_fields, ticket_warnings) =
        Release_io.close_tickets_fields ~dry_run:true ~reason:treasons ~ids:map_closes_tickets in
      let extra_warnings =
        (if manifest_opt = None then [ Backpack.warning_no_repo_config () ] else [])
        @ clamp_warnings @ ticket_warnings in
      let (released_desks, kept_desks, branch_deleted, warnings) =
        Worktree.cleanup_map ~slug ~target ~source_tip ~dry_run:true in
      let v = `Assoc ([
        ("ok", `Bool true);
        ("mode", json_str "map");
        ("map", json_str slug);
        ("map_status", json_str map_status_after);
        ("promoted_quests", `List (List.map json_str promoted));
        ("unfinished_quests", `List (List.map json_str unfinished));
      ] @ lc_fields @ [
        ("target", json_str target);
        ("strategy", json_str strategy);
        ("drift_kind", json_str (Release.drift_kind_to_string drift));
        ("verified_merged", json_str verified_merged);
        ("conflicts", `List []);
        ("attempts", `Int attempt);
        ("previous_tag", Release_io.opt_json prev_tag);
        ("version", Release_io.opt_json next_ver);
        ("tag", Release_io.opt_json tag_opt);
        ("declared_bump", json_str (Release.bump_to_string declared_bump));
        ("bump", json_str (Release.bump_to_string bump));
        ("commit", json_str source_tip);
        ("release_kind", json_str release_kind);
        ("repo", Release_io.opt_json gh_repo);
        ("release_url", `Null);
        ("installed_prefix", `Null);
        ("deploy_status", json_str "skipped");
        ("deployments", `List []);
        ("ready_to_release", `Bool (blockers = []));
        ("worktree_blockers", `List (List.map Release_io.worktree_blocker_to_json blockers));
        ("preview_digest", json_str preview_digest);
        ("dry_run", `Bool true);
        ("notes", json_str notes.Release.body);
      ] @ ticket_fields
        @ cleanup_fields ~extra_warnings released_desks kept_desks branch_deleted warnings) in
      Release_io.emit_verdict ~fmt:opts.fmt v;
      Ok 0
    end else begin
      let quest_files =
        List.filter_map (fun (_q, qj_path, raw_opt) ->
          match raw_opt with
          | Some raw ->
              (match Quest_spec.rewrite_quest_status_json ~new_status:"landed" raw with
               | Ok updated when updated <> raw -> Some (qj_path, updated)
               | _ -> None)
          | None -> None) promoted_qjs in
      let* map_files =
        let cur_map_raw = Option.value (git_show base_tree lm.lm_path) ~default:lm.lm_raw in
        match Quest_map.rewrite_map_status_json ~new_status:Quest_map.Map_landed cur_map_raw with
        | Ok updated_map ->
            Ok (if updated_map <> cur_map_raw then [ (lm.lm_path, updated_map) ] else [])
        | Error msg ->
            cli_error Names.e_invalid_spec
              (`Assoc [ ("file", json_str lm.lm_path); ("detail", json_str msg) ])
              ("Failed to rewrite map status to landed in " ^ lm.lm_path ^ ": " ^ msg) 1 in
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
      let files = quest_files @ map_files @ ver_files in
      let* new_tip =
        if strategy = "fast_forward" && files = [] then Ok source_tip
        else
          let msg = map_release_commit_msg ~slug ~tag_opt ~body_summary:notes.Release.body in
          Release_io.plumbing_commit ~base_tree ~parents ~files ~msg in
      let* tag_obj_opt =
        match tag_opt with
        | Some t ->
            let+ obj = Release_io.plumbing_mktag ~commit:new_tip ~tag:t ~message:notes.Release.body in
            Some obj
        | None -> Ok None in

      let* () = Store.check_write_ready_r () in
      let* ack_row_id = Release_io.claim_release_ack_r ~scope ~id auth in

      match Release_io.try_atomic_cas_update ~target ~new_tip ~old_target_tip:target_tip ~tag_opt ~tag_obj_opt with
      | Error err_s ->
          Release_io.rollback_release_ack_opt ack_row_id;
          if attempt >= max_attempts then
            cli_error Names.e_stale_world
              (`Assoc [ ("target", json_str target); ("tag", Release_io.opt_json tag_opt);
                        ("attempts", `Int attempt); ("detail", json_str err_s) ])
              "Target branch moved or release tag already exists; re-read and retry." 1
          else try_release (attempt + 1)
      | Ok () ->
          Release_io.sync_clean_worktrees target_wts;
          let reason = match opts.reason with
            | Some r when r <> "" -> r
            | _ -> "release map " ^ slug in
          let* () =
            result_iter (fun q ->
              match fold_quest q with
              | Some (_, qs, _, _, qtext) when Release_io.quest_promoted_info qtext = None ->
                  Release_io.append_quest_promote_line ~quest:q ~from_st:qs.st ~commit:new_tip
                    ~tag:tag_opt ~bump_str:(Release.bump_to_string bump) ~target
                    ~release_kind ~reason ~id ~auth
              | _ -> Ok ()) promoted in
          let decider = Store.decider_to_string id.decider in
          let* () =
            Map_store.promote_map ~root ~slug ~branch:map_branch ~commit_sha:new_tip
              ~decider ~reason in
          let treasons = Release_io.ticket_close_reason ~label:("map " ^ slug) ~tag_opt ~commit:new_tip in
          let (ticket_fields, ticket_warnings) =
            Release_io.close_tickets_fields ~dry_run:false ~reason:treasons ~ids:map_closes_tickets in
          let* release_url =
            match tag_opt, gh_repo with
            | Some t, Some r ->
                Release_io.push_and_create_gh_release ~remote:opts.remote ~target ~tag:t ~repo:r
                  ~title:notes.Release.title ~body:notes.Release.body ~commit:new_tip
            | _ -> Ok None in
          let (released_desks, kept_desks, branch_deleted, warnings) =
            Worktree.cleanup_map ~slug ~target ~source_tip:new_tip ~dry_run:false in
          let* (installed_prefix, pd) =
            Release_io.run_post_tag_deploy ?on_release_deploy ~opts ~target_wts ~tag_opt
              ~next_ver ~new_tip ~decider () in
          if pd.pd_status = "failed" then begin
            let v =
              Release_io.deploy_failure_verdict ~tag_opt ~commit:new_tip
                ~released_desks ~kept_desks ~branch_deleted ~pd in
            Release_io.emit_verdict ~fmt:opts.fmt v;
            Ok 1
          end else begin
            let v = `Assoc ([
              ("ok", `Bool true);
              ("mode", json_str "map");
              ("map", json_str slug);
              ("map_status", json_str map_status_after);
              ("promoted_quests", `List (List.map json_str promoted));
              ("unfinished_quests", `List (List.map json_str unfinished));
            ] @ lc_fields @ [
              ("target", json_str target);
              ("strategy", json_str strategy);
              ("drift_kind", json_str (Release.drift_kind_to_string drift));
              ("verified_merged", json_str verified_merged);
              ("attempts", `Int attempt);
              ("previous_tag", Release_io.opt_json prev_tag);
              ("version", Release_io.opt_json next_ver);
              ("tag", Release_io.opt_json tag_opt);
              ("declared_bump", json_str (Release.bump_to_string declared_bump));
              ("bump", json_str (Release.bump_to_string bump));
              ("commit", json_str new_tip);
              ("release_kind", json_str release_kind);
              ("repo", Release_io.opt_json gh_repo);
              ("release_url", Release_io.opt_json release_url);
              ("installed_prefix", Release_io.opt_json installed_prefix);
              ("deploy_status", json_str pd.pd_status);
              ("deployments", `List pd.pd_deployments);
              ("preview_digest", json_str preview_digest);
            ] @ Release_io.auth_verdict_fields ~id auth @ [
              ("dry_run", `Bool false);
              ("notes", json_str notes.Release.body);
            ] @ ticket_fields
              @ cleanup_fields ~extra_warnings:(clamp_warnings @ ticket_warnings) released_desks kept_desks branch_deleted warnings) in
            Release_io.emit_verdict ~fmt:opts.fmt v;
            Ok 0
          end
    end in
  try_release 1
