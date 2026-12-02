(* map_release_io — atomic CAS promotion & semver release for `bp3 release --map <slug>`
   (quest-maps map.3, Ticket #15). Lives in bp3_map (one-way dep on bp3_quest) to avoid
   circular dune dependencies while reusing Release and Release_io plumbing directly. *)

open Gitx
open Store

let map_release_commit_msg ~slug ~partial ~tag_opt ~body_summary =
  let scope = if partial then " (partial)" else "" in
  let subj =
    match tag_opt with
    | Some t -> Printf.sprintf "chore(release): %s (map %s%s)" t slug scope
    | None -> Printf.sprintf "chore(promote): map %s%s" slug scope in
  Printf.sprintf "%s\n\n%s\n" subj body_summary

let quest_bump_at ~source_tip q =
  let qjson_bump =
    match git_show source_tip (Store.quest_json_path q) with
    | Some raw ->
        (match Quest_spec.parse_string raw with
         | Ok spec when String.trim spec.Quest_spec.bump <> "" -> Some spec.Quest_spec.bump
         | _ -> None)
    | None -> None in
  let raw_opt =
    match qjson_bump with
    | Some _ as b -> b
    | None ->
        let qpath = Layout.quest_dir q ^ "/" ^ Layout.quest_file in
        (match git_show source_tip qpath with
         | Some txt -> (Release.parse_quest_md txt).Release.bump
         | None -> None) in
  match raw_opt with
  | None -> None
  | Some b_str ->
      (match Release.parse_bump b_str with
       | Some b -> Some b
       | None ->
           err Names.e_bump_missing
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

let run (opts : Release_io.opts) id =
  let slug = match opts.map with Some s -> s | None -> usage "--map needs a map slug" in
  check_slug slug;
  if not opts.dry_run && not id.decider_human then
    err Names.e_human_required
      (`Assoc [ ("mode", json_str "map"); ("map", json_str slug) ])
      "Releasing a map requires a human decision (BP3_DECIDER=human); use --dry-run to preview." 1;

  let manifest_opt = Release_io.load_manifest () in
  let manifest_target =
    match manifest_opt with Some cfg -> cfg.Backpack.release_target | None -> None in
  let target = Release_io.detect_target_branch (Release_io.first_some opts.target manifest_target) in
  let target_ref = "refs/heads/" ^ target in
  let map_branch = Layout.map_branch slug in
  let map_ref = "refs/heads/" ^ map_branch in

  let source_tip =
    match ref_tip map_ref with
    | Some s -> s
    | None -> not_found "branch" map_branch in

  let map_wts = map_desk_dirs ~slug map_ref in
  if not opts.dry_run then begin
    Release_io.check_clean_dir (current_root ());
    List.iter Release_io.check_clean_dir map_wts
  end;

  let root = current_root () in
  let lm = Quest_map_io.load_map_from_ref ~root ~slug (Some map_branch) in
  let facts = Quest_map_io.collect_facts ~root ~spec:lm.lm_spec ~map_branch:(Some map_branch) in
  let ev = Quest_map.evaluate lm.lm_spec facts in

  let promoted = ev.ev_landed_in_map in
  if promoted = [] then
    err Names.e_not_ready
      (`Assoc [ ("map", json_str slug); ("branch", json_str map_branch) ])
      ("No landed_in_map quests ready to release on " ^ map_branch ^ ".") 1;

  let unfinished =
    List.filter_map (fun (lq : Quest_map.live_quest) ->
      match lq.lq_status with
      | Quest_map.Landed | Landed_in_map | Icebox | Canceled -> None
      | _ -> Some lq.lq_spec.q_slug) ev.ev_quests in
  if unfinished <> [] && not opts.partial then
    err Names.e_map_incomplete
      (`Assoc [ ("map", json_str slug);
                ("unfinished", `List (List.map json_str unfinished));
                ("landed_in_map", `List (List.map json_str promoted)) ])
      ("Map " ^ slug ^ " has unfinished quests (" ^ String.concat ", " unfinished
       ^ "); finish them or pass --partial.") 1;

  let effective_lifecycle =
    match lm.lm_spec.Quest_map.lifecycle with
    | Some lc -> Some (lc, Quest_spec.Map_src)
    | None ->
        (match manifest_opt with
         | Some cfg -> Some (cfg.Backpack.lifecycle, Quest_spec.Repo_src)
         | None -> None) in
  let bumps = List.filter_map (quest_bump_at ~source_tip) promoted in
  let declared_bump = Release.max_bump ~default:Release.Minor bumps in
  let explicit_bump =
    match opts.bump with
    | Some b_str ->
        (match Release.parse_bump b_str with
         | Some b -> Some b
         | None -> usage ("invalid --bump: " ^ b_str ^ " (expected major|minor|patch|none)"))
    | None -> None in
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

  let map_status_after =
    if opts.partial then Quest_map.map_status_to_string lm.lm_spec.status
    else Quest_map.map_status_to_string Quest_map.Map_landed in

  let max_attempts = 3 in
  let rec try_release attempt =
    let target_tip =
      match ref_tip target_ref with
      | Some s -> s
      | None -> not_found "branch" target in
    let target_wts = Release_io.worktrees_on_branch target_ref in
    if not opts.dry_run then begin
      Release_io.check_clean_dir (current_root ());
      List.iter Release_io.check_clean_dir target_wts;
      List.iter Release_io.check_clean_dir map_wts
    end;

    let (strategy, drift, base_tree, parents, verified_merged) =
      if is_ancestor target_tip source_tip then
        ("fast_forward", Release.None_drift, source_tip, [ source_tip ], "none")
      else begin
        if opts.ff_only then
          err Names.e_not_fast_forward
            (`Assoc [ ("target", json_str target); ("target_tip", json_str target_tip);
                      ("source_tip", json_str source_tip) ])
            ("Target branch " ^ target ^ " moved ahead of " ^ map_branch ^ " (--ff-only).") 1;
        match Release_io.git_merge_tree ~ours:target_tip ~theirs:source_tip with
        | Error (`Conflict cs) ->
            err Names.e_merge_conflict
              (`Assoc [ ("target", json_str target); ("target_tip", json_str target_tip);
                        ("source_tip", json_str source_tip);
                        ("conflicts", `List (List.map json_str cs)) ])
              ("In-memory merge of " ^ map_branch ^ " into " ^ target ^ " conflicted; resolve conflicts and retry.") 1
        | Error (`Git_error detail) ->
            err Names.e_stale_world
              (`Assoc [ ("target", json_str target); ("detail", json_str detail) ])
              "git merge-tree failed while preparing map CAS merge." 1
        | Ok merged_tree ->
            let d = match Release_io.git_drifted_files ~source_tip ~target_tip with
              | Ok drifted -> Release.classify_drift ~quest:None drifted
              | Error () -> Release.Code in
            let verified =
              if opts.dry_run then "none"
              else Release_io.verify_merged_tree ~merged_tree ~parents:[ target_tip; source_tip ] ~drift:d ~attempt in
            ("merge", d, merged_tree, [ target_tip; source_tip ], verified)
      end in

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

    let commits = Release_io.commits_since prev_tag source_tip in
    let notes =
      Release.render_map_what_changed
        ~map_id:slug ~map_title:lm.lm_spec.title ~map_tldr:lm.lm_spec.tldr
        ~map_path:lm.lm_path ~partial:opts.partial
        ~tag:(Option.value tag_opt ~default:slug) ~prev_tag
        ~promoted:promoted_summaries ~commit_subjects:commits in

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
      let extra_warnings =
        (if manifest_opt = None then [ Backpack.warning_no_repo_config () ] else [])
        @ clamp_warnings in
      let (released_desks, kept_desks, branch_deleted, warnings) =
        if opts.partial then ([], [], false, [])
        else Worktree.cleanup_map ~slug ~target ~source_tip ~dry_run:true in
      let v = `Assoc ([
        ("ok", `Bool true);
        ("mode", json_str "map");
        ("map", json_str slug);
        ("partial", `Bool opts.partial);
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
        ("dry_run", `Bool true);
        ("notes", json_str notes.Release.body);
      ] @ cleanup_fields ~extra_warnings released_desks kept_desks branch_deleted warnings) in
      Release_io.emit_verdict ~fmt:opts.fmt v; 0
    end else begin
      let files = ref [] in
      List.iter (fun q ->
        let qj_path = Store.quest_json_path q in
        (match git_show base_tree qj_path with
         | Some raw ->
             (match Quest_spec.rewrite_quest_status_json ~new_status:"landed" raw with
              | Ok updated when updated <> raw -> files := (qj_path, updated) :: !files
              | _ -> ())
         | None -> ());
        let qpath = Layout.quest_dir q ^ "/" ^ Layout.quest_file in
        match git_show base_tree qpath with
        | Some txt ->
            let updated = Release.set_quest_status_landed txt in
            if updated <> txt then files := (qpath, updated) :: !files
        | None -> ()) promoted;
      if not opts.partial then begin
        let cur_map_raw =
          match git_show base_tree lm.lm_path with
          | Some t -> t
          | None -> lm.lm_raw in
        match Quest_map.rewrite_map_status_json ~new_status:Quest_map.Map_landed cur_map_raw with
        | Ok updated_map ->
            if updated_map <> cur_map_raw then files := (lm.lm_path, updated_map) :: !files
        | Error msg ->
            err Names.e_invalid_spec
              (`Assoc [ ("file", json_str lm.lm_path); ("detail", json_str msg) ])
              ("Failed to rewrite map status to landed in " ^ lm.lm_path ^ ": " ^ msg) 1
      end;
      (match next_ver with
       | Some nv ->
           if repo_mode () = "self" then begin
             match git_show base_tree "src/quest/gitx.ml" with
             | Some gitx_txt ->
                 (match Release.sync_bp3_version ~new_version:nv gitx_txt with
                  | Ok updated -> files := ("src/quest/gitx.ml", updated) :: !files
                  | Error msg ->
                      err Names.e_stale_world (`Assoc [ ("detail", json_str msg) ]) msg 1)
             | None -> ()
           end else begin
             match git_show base_tree "VERSION" with
             | Some _ -> files := ("VERSION", nv ^ "\n") :: !files
             | None -> ()
           end
       | None -> ());
      let files = List.rev !files in
      let new_tip =
        if strategy = "fast_forward" && files = [] then source_tip
        else
          let msg = map_release_commit_msg ~slug ~partial:opts.partial ~tag_opt ~body_summary:notes.Release.body in
          Release_io.plumbing_commit ~base_tree ~parents ~files ~msg in
      let tag_obj_opt =
        match tag_opt with
        | Some t -> Some (Release_io.plumbing_mktag ~commit:new_tip ~tag:t ~message:notes.Release.body)
        | None -> None in

      match Release_io.try_atomic_cas_update ~target ~new_tip ~old_target_tip:target_tip ~tag_opt ~tag_obj_opt with
      | Error err_s ->
          if attempt >= max_attempts then
            err Names.e_stale_world
              (`Assoc [ ("target", json_str target); ("tag", Release_io.opt_json tag_opt);
                        ("attempts", `Int attempt); ("detail", json_str err_s) ])
              "Target branch moved or release tag already exists; re-read and retry." 1
          else try_release (attempt + 1)
      | Ok () ->
          Release_io.sync_clean_worktrees target_wts;

          let reason = match opts.reason with
            | Some r when r <> "" -> r
            | _ -> "release map " ^ slug ^ (if opts.partial then " (partial)" else "") in
          List.iter (fun q ->
            match fold_quest q with
            | Some (_, qs, _, _, qtext) when Release_io.quest_promoted_info qtext = None ->
                Release_io.append_quest_promote_line ~quest:q ~from_st:qs.st ~commit:new_tip
                  ~tag:tag_opt ~bump_str:(Release.bump_to_string bump) ~target
                  ~release_kind ~reason ~id
            | _ -> ()) promoted;

          let release_url =
            match tag_opt, gh_repo with
            | Some t, Some r ->
                Release_io.push_and_create_gh_release ~remote:opts.remote ~target ~tag:t ~repo:r
                  ~title:notes.Release.title ~body:notes.Release.body ~commit:new_tip
            | _ -> None in

          let installed_prefix =
            let env_skip = Sys.getenv_opt "BP3_RELEASE_NO_INSTALL" = Some "1" in
            let install_root = match target_wts with wt :: _ -> wt | [] -> current_root () in
            match repo_mode (), tag_opt, next_ver with
            | "self", Some t, Some nv when not opts.no_install && not env_skip ->
                !Release_io.self_install_hook ~install_root ~tag:t ~version:nv ~commit:new_tip
            | _ -> None in

          let (released_desks, kept_desks, branch_deleted, warnings) =
            if opts.partial then ([], [], false, [])
            else Worktree.cleanup_map ~slug ~target ~source_tip:new_tip ~dry_run:false in

          let v = `Assoc ([
            ("ok", `Bool true);
            ("mode", json_str "map");
            ("map", json_str slug);
            ("partial", `Bool opts.partial);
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
            ("dry_run", `Bool false);
            ("notes", json_str notes.Release.body);
          ] @ cleanup_fields ~extra_warnings:clamp_warnings released_desks kept_desks branch_deleted warnings) in
          Release_io.emit_verdict ~fmt:opts.fmt v; 0
    end in
  try_release 1
