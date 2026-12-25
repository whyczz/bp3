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

let quest_bump_at ~root ~source_tip q =
  let* book = Map_store.optional_blob root (Some source_tip) (Store.quest_json_path q) in
  let raw_opt =
    match book with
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

let self_at ~root ~base_tree =
  let tracked path =
    let+ entries = Map_store.git_read root path ["ls-tree";"-r";"-z";base_tree;"--";path] in
    entries <> "" in
  let* engine = tracked Layout.engine_src in
  let+ tool = tracked "bin/bp3" in engine && tool

let stamp_files ~self ~root ~base_tree ~promoted ~map_path ~next_ver =
  let transform path rewrite acc =
    let* files = acc in
    let* blob = Map_store.blob ~root ~commit:base_tree path in
    match rewrite blob.bytes with
    | Ok updated -> Ok ((path,updated)::files)
    | Error _ -> Release_io.stamp_failure path in
  let quests = List.fold_left (fun acc q ->
      transform (Store.quest_json_path q)
        (Quest_spec.rewrite_quest_status_json ~new_status:"landed") acc)
      (Ok []) promoted in
  let* books = transform map_path
      (Quest_map.rewrite_map_status_json ~new_status:Quest_map.Map_landed) quests in
  match next_ver with
  | None -> Ok books
  | Some new_version when self ->
      transform "src/quest/gitx.ml" (Release.sync_bp3_version ~new_version) (Ok books)
  | Some version ->
      let+ version_file = Map_store.optional_blob root (Some base_tree) "VERSION" in
      match version_file with None -> books | Some _ -> ("VERSION",version ^ "\n")::books

(* A different release spelling must not carry an active reviewed map's
   work into the target. Check durable merge and node evidence as well as
   live refs: a branch may already have been moved or removed. *)
(* Inclusion-exclusion over Git's reachable sets catches shared intermediate
   commits even when neither tip is an ancestor of the other. *)
let disjoint_since ~root ~slug ~baseline protected proposed =
  let count heads =
    let* raw = Map_store.git_read root slug
        (["rev-list";"--count"] @ heads @ ["--not";baseline;"--"]) in
    match int_of_string_opt (String.trim raw) with
    | Some n when n>=0 -> Ok n
    | _ -> Map_store.invalid slug "Cannot count release ancestry" in
  match protected with
  | [] -> Ok true
  | _ ->
      let* left = count protected in
      let* right = count proposed in
      let+ union = count (protected @ proposed) in
      union=left+right

let guard_alternate ~except ~root ~quests ~tips:proposed ~target =
  let inspect db repo_id acc (row:Map_store.map_row) =
    let* () = acc in
    let slug = row.mr_slug in
    if Some slug=except then Ok () else
    let events = Map_store.events_in db repo_id slug in
    let* pinned = Map_store.policy_of_events slug events in
    let* policy = match pinned with
      | Some _ -> Ok pinned
      | None -> Map_store.resolve_policy ~root ~slug ~branch:row.mr_branch ~allow_pin:true events in
    match policy with
    | None -> Ok ()
    | Some p ->
        let* approved = Map_store.map_at ~root slug (Some p.revision) in
        let* members = match approved with
          | Some (spec,Some _) -> Ok (List.map (fun q -> q.Quest_map.q_slug) spec.quests)
          | _ -> Map_store.invalid slug "Missing approved integration map" in
        let branches = row.mr_branch :: List.map Layout.work_branch members in
        let refuse () = Quest_map_io.not_ready slug "Release this work through its reviewed map" in
        if List.mem target branches || List.exists (fun q -> List.mem q quests) members then refuse () else
        let* tips = List.fold_left (fun acc branch ->
          let* prior = acc in
          let+ tip = Map_store.fresh_tip ~root branch in
          Option.to_list tip @ prior) (Ok []) branches in
        let merges = List.filter_map (fun e -> match e.Quest_map.me_edge with
          | "quest_merged" | "wave_pass" -> e.me_commit_sha
          | _ -> None) events in
        let revisions = List.concat_map (fun quest ->
          Store_db.list_nodes_in db ~repo_id ~quest |> List.concat_map (fun n ->
            Store_db.read_node_events_in db ~repo_id ~quest ~node:n.Store_db.n_node
            |> List.filter_map (fun e ->
              if e.Store_db.ev_edge="handoff" then e.ev_commit_sha else None))) members in
        let baseline = Option.value (Map_store.upstream events) ~default:p.revision in
        let* separate = disjoint_since ~root ~slug ~baseline
            (List.sort_uniq String.compare (tips @ merges @ revisions)) proposed in
        if not separate then refuse () else
        (* Even a recorded upstream cannot exempt actual handoffs or merges. *)
        let check acc commit =
          let* () = acc in
          let* shared = Quest_map_io.ancestry ~root commit baseline in
          if not shared then Ok () else
          let* clean = disjoint_since ~root ~slug ~baseline:p.revision [commit] proposed in
          if clean then Ok () else refuse () in
        if baseline=p.revision then Ok () else
          List.fold_left check (Ok ()) (List.sort_uniq String.compare (merges @ revisions)) in
  Map_store.with_repo_read_r ~root ~default:(Ok ()) (fun db repo_id ->
    List.fold_left (inspect db repo_id) (Ok ()) (Map_store.active_in db repo_id))
  |> Result.join

let terminal_proof db ~repo_id ~root ~slug ~source ~target ~target_tip ~promoted policy =
  let open Quest_map_io in
  let* row = Map_store.require_active_in ~root db ~repo_id ~slug ~edge:"promote" in
  let events = Map_store.events_in db repo_id slug in
  let wave = row.mr_current_wave - 1 in
  let* proof = Map_store.reviewed_pass ~slug ~wave events in
  match proof with
  | None -> not_ready slug "Require current terminal gate and independent review"
  | Some (pass,attempt,receipt,subject) ->
      let* c = wave_candidate db ~repo_id ~root ~slug ~wave ~policy events in
      let owners = List.map (fun r -> r.Quest_map.owner) c.rows in
      if Map_store.reframe_scopes events<>[] || c.contract=None ||
         List.sort compare owners <> List.sort compare promoted then
        not_ready slug "Require complete reviewed contributors"
      else if target<>policy.target || c.source<>source || c.target<>target_tip ||
              c.subject<>subject || pass.me_commit_sha<>Some source then
        wave_error slug Names.e_stale_world "Reviewed source, target or contributor bindings changed"
      else Ok (pass.me_id,attempt,receipt)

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

  let root = current_root () in
  let* row = Map_store.get_map ~root slug in
  let* () = match row with
    | Some r when r.mr_status<>Quest_map.Map_active ->
        Map_store.illegal_map_edge_r ~slug ~status:r.mr_status ~edge:"promote"
    | _ -> Ok () in
  let* events = Map_store.list_events ~root slug in
  let* policy = Map_store.resolve_policy ~root ~slug ~branch:map_branch ~allow_pin:false events in
  let* source = Map_store.fresh_tip ~root map_branch in
  let* source_tip =
    match source with
    | Some s -> Ok s
    | None -> cli_not_found "branch" map_branch in

  let map_wts = map_desk_dirs ~slug map_ref in
  let* () =
    if opts.dry_run then Ok ()
    else
      Release_io.check_worktree_blockers
        (Release_io.collect_worktree_blockers (current_root () :: map_wts)) in

  let* lm = Quest_map_io.load_map_from_ref_r ~root ~slug (Some source_tip) in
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
      let* b = quest_bump_at ~root ~source_tip q in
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

  let try_release attempt =
    let* live_target = Map_store.fresh_tip ~root target in
    let* target_tip =
      match live_target with
      | Some s -> Ok s
      | None -> cli_not_found "branch" target in
    let guard tips = guard_alternate ~except:(Some slug) ~root ~quests:promoted ~tips ~target in
    let* () = guard [source_tip;target_tip] in
    let* reviewed = match policy with
      | None -> Ok None
      | Some p ->
          let check db repo_id =
            let+ proof = terminal_proof db ~repo_id ~root ~slug ~source:source_tip
                ~target ~target_tip ~promoted p in Some proof in
          Map_store.with_repo_read_r ~root
            ~default:(Quest_map_io.not_ready slug "Missing active reviewed map") check
          |> Result.join in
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
          if opts.ff_only || reviewed<>None then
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
              | Ok drifted -> Release.classify_drift ~quest:None drifted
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

    (* Ticket validation only. Stamps use exact blobs from the base tree. *)
    let* promoted_qjs =
      List.fold_right (fun q acc ->
        let* rest = acc in
        let path = Store.quest_json_path q in
        let+ bytes = Map_store.optional_blob root (Some base_tree) path in
        (q,path,bytes)::rest) promoted (Ok []) in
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
      let* preview = match policy,reviewed with
        | Some p,Some (proof,_,_) ->
            let* self = self_at ~root ~base_tree in
            let+ files = stamp_files ~self ~root ~base_tree ~promoted ~map_path:lm.lm_path ~next_ver in
            let stamp (path,bytes) =
              `Assoc ["path",json_str path;"sha256",json_str (Blueprint.sha256 bytes)] in
            ["target_ref",json_str target_ref;"target_tip",json_str target_tip;
             "graph_digest",json_str p.graph;"reviewed_pass",`Int proof;
             "stamp_plan",`List (List.map stamp files)]
        | _ -> Ok [] in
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
      ] @ preview @ [
        ("ready_to_release", `Bool (blockers = [] && reviewed=None));
        ("worktree_blockers", `List (List.map Release_io.worktree_blocker_to_json blockers));
        ("preview_digest", json_str preview_digest);
        ("dry_run", `Bool true);
        ("notes", json_str notes.Release.body);
      ] @ ticket_fields
        @ cleanup_fields ~extra_warnings released_desks kept_desks branch_deleted warnings) in
      Release_io.emit_verdict ~fmt:opts.fmt v;
      Ok 0
    end else begin
      let* () = match reviewed with
        | Some _ -> Quest_map_io.not_ready slug "Reviewed promotion requires a recoverable claim"
        | None -> Ok () in
      let* self = self_at ~root ~base_tree in
      let plan () = stamp_files ~self ~root ~base_tree ~promoted ~map_path:lm.lm_path ~next_ver in
      let* files = plan () in
      let msg = map_release_commit_msg ~slug ~tag_opt ~body_summary:notes.Release.body in
      let* new_tip = Release_io.plumbing_commit ~base_tree ~parents ~files ~msg in
      let* expected = plan () in
      let* () = Release_io.verify_stamp ~root ~base_tree ~parents ~files:expected ~commit:new_tip in
      let* tag_obj_opt =
        match tag_opt with
        | Some t ->
            let+ obj = Release_io.plumbing_mktag ~commit:new_tip ~tag:t ~message:notes.Release.body in
            Some obj
        | None -> Ok None in

      let* () = Store.check_write_ready_r () in
      let* () = guard [new_tip] in
      let* ack_row_id = Release_io.claim_release_ack_r ~scope ~id auth in

      match Release_io.try_atomic_cas_update ~source:(Some (map_ref,source_tip)) ~target ~new_tip ~old_target_tip:target_tip ~tag_opt ~tag_obj_opt with
      | Error err_s ->
          Release_io.rollback_release_ack_opt ack_row_id;
          cli_error Names.e_stale_world
              (`Assoc [ ("target", json_str target); ("tag", Release_io.opt_json tag_opt);
                        ("attempts", `Int attempt); ("detail", json_str err_s) ])
              "Source or target moved, or tag creation failed. Recheck both refs before retrying." 1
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
