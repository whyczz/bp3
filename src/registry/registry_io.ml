(* registry_io — thin filesystem, canonical Repo_store, atomic symlink, and
   timeout-bounded zero-shell subprocess I/O for `bp3 registry`.
   Strictly read-only when BP3_DB is absent on list|find|status|history. *)

open Gitx
open Syntax.Result_syntax

let default_cmd_timeout_s = 120.0
let probe_timeout_s = 5.0
let max_capture_bytes = 65536

let getenv_nonempty name =
  match Sys.getenv_opt name with
  | Some s when String.trim s <> "" -> Some (String.trim s)
  | _ -> None

let bin_dir () =
  match getenv_nonempty "BP3_TOOL_BIN_DIR" with
  | Some d -> d
  | None -> Filename.concat (Skills_io.global_home ()) ".local/bin"

let pi_ext_dir () =
  match getenv_nonempty "BP3_TOOL_PI_EXT_DIR" with
  | Some d -> d
  | None -> Filename.concat (Skills_io.global_home ()) ".pi/agent/extensions"

let cmd_timeout_s () =
  match getenv_nonempty "BP3_REGISTRY_CMD_TIMEOUT_S" with
  | Some raw ->
      (match float_of_string_opt raw with
       | Some v when v >= 1.0 && v <= 600.0 -> v
       | _ -> default_cmd_timeout_s)
  | None -> default_cmd_timeout_s

let current_decider () =
  Option.value ~default:"agent" (getenv_nonempty "BP3_DECIDER")

let dedup_preserve_order xs =
  let rec go seen acc = function
    | [] -> List.rev acc
    | x :: rest ->
        if List.mem x seen then go seen acc rest
        else go (x :: seen) (x :: acc) rest in
  go [] [] xs

(* ---------- Canonical binary & Pi extension helpers (zero PATH fallback) ---------- *)

let canonical_bin_path ~root ~bin =
  if String.contains bin '/' then Filename.concat root bin
  else Filename.concat (Filename.concat root "bin") bin

let bin_link_name ~bin = Filename.basename bin

let is_valid_pi_extension_dir dir =
  Skills_io.is_dir dir
  && (Skills_io.file_exists (Filename.concat dir "index.ts")
      || Skills_io.file_exists (Filename.concat dir "index.js")
      || Skills_io.file_exists (Filename.concat dir "package.json"))

(* ---------- Symlink inspection & POSIX atomic swap ---------- *)

let observe_dest path : Registry.observed_dest =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Registry.Dest_missing
  | exception Unix.Unix_error _ -> Registry.Dest_missing
  | st ->
      (match st.Unix.st_kind with
       | Unix.S_DIR -> Registry.Dest_dir
       | Unix.S_LNK ->
           let target =
             try Unix.readlink path
             with Unix.Unix_error _ -> "" in
           let target_exists =
             try ignore (Unix.stat path); true
             with Unix.Unix_error _ -> false in
           Registry.Dest_symlink { target; target_exists }
       | _ -> Registry.Dest_file)

let symlink_seq = ref 0

let atomic_symlink ~target ~dest : (unit, cli_err) result =
  let dir = Filename.dirname dest in
  let base = Filename.basename dest in
  incr symlink_seq;
  let tmp = Printf.sprintf "%s/.%s.%d.%d.lnk.tmp" dir base (Unix.getpid ()) !symlink_seq in
  try
    Util.mkdir_p dir;
    Unix.symlink target tmp;
    let moved = ref false in
    Fun.protect
      ~finally:(fun () ->
        if not !moved then
          try Unix.unlink tmp with Unix.Unix_error _ -> ())
      (fun () ->
        Unix.rename tmp dest;
        moved := true);
    Ok ()
  with
  | Unix.Unix_error (e, fn, _) ->
      cli_error Names.e_io (`Assoc [ ("dest", json_str dest); ("target", json_str target) ])
        (Printf.sprintf "Failed to symlink %s -> %s (%s: %s)" dest target fn (Unix.error_message e)) 1
  | Sys_error m ->
      cli_error Names.e_io (`Assoc [ ("dest", json_str dest); ("target", json_str target) ])
        (Printf.sprintf "Failed to symlink %s -> %s: %s" dest target m) 1

(* ---------- Zero-shell bounded subprocess runner ---------- *)

let rec waitpid_eintr pid =
  try snd (Unix.waitpid [] pid)
  with Unix.Unix_error (Unix.EINTR, _, _) -> waitpid_eintr pid

let kill_best_effort pid =
  try Unix.kill pid Sys.sigkill with Unix.Unix_error _ -> ()

let close_best_effort fd =
  try Unix.close fd with Unix.Unix_error _ -> ()

let with_cwd ~cwd f =
  let orig = Sys.getcwd () in
  Unix.chdir cwd;
  Fun.protect
    ~finally:(fun () -> try Unix.chdir orig with Unix.Unix_error _ -> ())
    f

let build_child_env ~overrides ~unset_keys =
  let key_of kv =
    match String.index_opt kv '=' with
    | Some i -> String.sub kv 0 i
    | None -> kv in
  let override_keys = List.map fst overrides in
  let inherited =
    Array.to_list (Unix.environment ())
    |> List.filter (fun kv ->
         let k = key_of kv in
         (not (List.mem k unset_keys)) && (not (List.mem k override_keys))) in
  let merged_overrides =
    List.map (fun (k, v) -> k ^ "=" ^ v) overrides in
  Array.of_list (merged_overrides @ inherited)

let run_argv_timeout ?timeout_s ?(overrides = []) ?(unset_keys = []) ~cwd ~argv ()
  : (int * string, string) result =
  match argv with
  | [] -> Error "empty command argv"
  | exe :: _ ->
      let timeout = Option.value timeout_s ~default:(cmd_timeout_s ()) in
      let argv_arr = Array.of_list argv in
      let env_arr = build_child_env ~overrides ~unset_keys in
      let label = String.concat " " argv in
      let pipes_res =
        try
          let null_in = Unix.openfile "/dev/null" [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 in
          let (out_r, out_w) =
            try Unix.pipe ~cloexec:true ()
            with Unix.Unix_error _ as ex -> close_best_effort null_in; raise ex in
          Ok (null_in, out_r, out_w)
        with Unix.Unix_error (e, fn, _) ->
          Error (Printf.sprintf "failed to open pipes for `%s` (%s: %s)" label fn (Unix.error_message e)) in
      match pipes_res with
      | Error _ as err -> err
      | Ok (null_in, out_r, out_w) ->
          let spawn_res =
            try
              with_cwd ~cwd (fun () ->
                Ok (Unix.create_process_env exe argv_arr env_arr null_in out_w out_w))
            with
            | Unix.Unix_error (e, _, _) ->
                Error (Printf.sprintf "failed to exec `%s`: %s" label (Unix.error_message e))
            | Sys_error m ->
                Error (Printf.sprintf "failed to chdir/exec `%s`: %s" label m) in
          close_best_effort null_in;
          close_best_effort out_w;
          match spawn_res with
          | Error _ as err ->
              close_best_effort out_r;
              err
          | Ok pid ->
              let buf = Buffer.create 4096 in
              let chunk = Bytes.create 4096 in
              let deadline = Unix.gettimeofday () +. timeout in
              let rec drain () =
                let rem = deadline -. Unix.gettimeofday () in
                if rem <= 0.0 then `Timed_out
                else
                  match
                    try `Ready (Unix.select [ out_r ] [] [] rem)
                    with
                    | Unix.Unix_error (Unix.EINTR, _, _) -> `Retry
                    | Unix.Unix_error (e, _, _) -> `Io_err (Unix.error_message e)
                  with
                  | `Retry -> drain ()
                  | `Io_err m -> `Io_err m
                  | `Ready ([], _, _) -> `Timed_out
                  | `Ready (_, _, _) ->
                      (match
                         try `Read (Unix.read out_r chunk 0 (Bytes.length chunk))
                         with
                         | Unix.Unix_error (Unix.EINTR, _, _) -> `Again
                         | Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK), _, _) -> `Again
                         | Unix.Unix_error (e, _, _) -> `Err (Unix.error_message e)
                       with
                       | `Again -> drain ()
                       | `Err m -> `Io_err m
                       | `Read 0 -> `Eof
                       | `Read n ->
                           let avail = max_capture_bytes - Buffer.length buf in
                           if avail > 0 then Buffer.add_subbytes buf chunk 0 (min n avail);
                           drain ()) in
              let outcome = Fun.protect ~finally:(fun () -> close_best_effort out_r) drain in
              match outcome with
              | `Timed_out ->
                  kill_best_effort pid;
                  ignore (waitpid_eintr pid);
                  Error (Printf.sprintf "command `%s` timed out after %.1fs" label timeout)
              | `Io_err m ->
                  kill_best_effort pid;
                  ignore (waitpid_eintr pid);
                  Error (Printf.sprintf "command `%s` read error: %s" label m)
              | `Eof ->
                  (match waitpid_eintr pid with
                   | Unix.WEXITED code -> Ok (code, String.trim (Buffer.contents buf))
                   | Unix.WSIGNALED s ->
                       Error (Printf.sprintf "command `%s` killed by signal %d" label s)
                   | Unix.WSTOPPED s ->
                       Error (Printf.sprintf "command `%s` stopped by signal %d" label s))

(* ---------- Bounded 5s git helpers ---------- *)

let git_latest_tag ~root =
  match
    run_argv_timeout ~timeout_s:probe_timeout_s ~cwd:root
      ~argv:[ "git"; "tag"; "-l"; "v*"; "--sort=-v:refname" ] ()
  with
  | Ok (0, out) when out <> "" ->
      (match String.split_on_char '\n' out with
       | first :: _ when String.trim first <> "" -> Some (String.trim first)
       | _ -> None)
  | _ -> None

let git_head_sha ~root =
  match
    run_argv_timeout ~timeout_s:probe_timeout_s ~cwd:root
      ~argv:[ "git"; "rev-parse"; "HEAD" ] ()
  with
  | Ok (0, out) when out <> "" -> Some out
  | _ -> None

let git_exact_tag_at ~root ~commit =
  match
    run_argv_timeout ~timeout_s:probe_timeout_s ~cwd:root
      ~argv:[ "git"; "describe"; "--tags"; "--exact-match"; commit ] ()
  with
  | Ok (0, out) when out <> "" -> Some out
  | _ -> None

let git_resolve_ref ~root ~ref_str =
  match
    run_argv_timeout ~timeout_s:probe_timeout_s ~cwd:root
      ~argv:[ "git"; "rev-parse"; "--verify"; ref_str ^ "^{commit}" ] ()
  with
  | Ok (0, out) when out <> "" -> Ok out
  | _ ->
      cli_error Names.e_not_found
        (`Assoc [ ("ref", json_str ref_str); ("root", json_str root) ])
        (Printf.sprintf "Git ref %S not found in %s." ref_str root) 2

(* ---------- Canonical Repo_store loading (read-only when DB absent) ---------- *)

let list_repos_readonly ?db_path () : (Repo_store.repo list, cli_err) result =
  if not (Registry_store.db_exists_for_read ?db_path ()) then Ok []
  else
    try Ok (Repo_store.list ?db_path ())
    with Db.Error (code, json) ->
      let detail = Yojson.Safe.to_string json in
      cli_error Names.e_db_error (`Assoc [ ("detail", json_str detail) ])
        ("Failed to read repo registry: " ^ detail) code

let summary_for_repo ~expected_repo root =
  match Context_spec.load_opt ~expected_repo root with
  | Ok (Some doc) -> doc.Context_spec.summary
  | _ -> ""

let load_all_entries ?db_path () : (Registry.registry_entry list, cli_err) result =
  let+ repos = list_repos_readonly ?db_path () in
  repos
  |> List.filter_map (fun (r : Repo_store.repo) ->
       if not (Skills_io.is_dir r.root_path) then None
       else
         match Backpack.load_opt r.root_path with
         | Ok (Some cfg) ->
             let summary = summary_for_repo ~expected_repo:cfg.repo r.root_path in
             Registry.entry_of_backpack ~repo_id:r.repo_id ~name:r.name
               ~root:r.root_path ~summary cfg
         | _ -> None)

let lookup_named_entry ?db_path ~repos name : (Registry.registry_entry, cli_err) result =
  let _ = db_path in
  match List.find_opt (fun (r : Repo_store.repo) -> r.name = name) repos with
  | None ->
      cli_error Names.e_not_found
        (`Assoc [ ("repo", json_str name) ])
        (Printf.sprintf "Repo %S is not registered; run `bp3 repo add` in its canonical root first." name) 2
  | Some r ->
      if not (Skills_io.is_dir r.root_path) then
        cli_error Names.e_not_found
          (`Assoc [ ("repo", json_str name); ("root_path", json_str r.root_path) ])
          (Printf.sprintf "Registered repo root does not exist: %s" r.root_path) 2
      else
        match Backpack.load_opt r.root_path with
        | Error detail ->
            cli_error Names.e_invalid_config
              (`Assoc [ ("repo", json_str name); ("file", json_str Layout.manifest_file); ("detail", json_str detail) ])
              ("Invalid " ^ Layout.manifest_file ^ " for " ^ name ^ ": " ^ detail) 1
        | Ok None ->
            cli_error Names.e_not_found
              (`Assoc [ ("repo", json_str name); ("reason", json_str "backpack.json missing") ])
              (Printf.sprintf "Repo %S has no backpack.json." name) 2
        | Ok (Some cfg) ->
            let summary = summary_for_repo ~expected_repo:cfg.repo r.root_path in
            (match Registry.entry_of_backpack ~repo_id:r.repo_id ~name:r.name
                     ~root:r.root_path ~summary cfg with
             | Some e -> Ok e
             | None ->
                 cli_error Names.e_not_found
                   (`Assoc [ ("repo", json_str name); ("reason", json_str "no tool, service targets, or capabilities") ])
                   (Printf.sprintf "Repo %S declares neither llm-tool domain, deployment.targets, nor provides/requires." name) 2)

(* ---------- 2A Tool link specs & inspection (zero subprocesses) ---------- *)

type link_spec = {
  lk_kind : string;
  lk_dest : string;
  lk_expected : string;
}

let tool_link_specs ~bin_dir ~pi_ext_dir (e : Registry.registry_entry) : link_spec list =
  let cfg = e.re_backpack in
  let bin = Registry.effective_bin_of_backpack cfg in
  let expected_bin = canonical_bin_path ~root:e.re_root ~bin in
  let primary =
    { lk_kind = "bin";
      lk_dest = Filename.concat bin_dir (bin_link_name ~bin);
      lk_expected = expected_bin } in
  let aliases =
    Registry.tool_aliases_of_backpack cfg
    |> List.map (fun alias ->
         { lk_kind = "alias";
           lk_dest = Filename.concat bin_dir alias;
           lk_expected = expected_bin }) in
  let pi_ext =
    match Option.bind cfg.tool (fun tm -> tm.tm_pi_extension) with
    | None -> []
    | Some rel ->
        [ { lk_kind = "pi_extension";
            lk_dest = Filename.concat pi_ext_dir e.re_name;
            lk_expected = Filename.concat e.re_root rel } ] in
  (primary :: aliases) @ pi_ext

let inspect_tool_links ~force ~bin_dir ~pi_ext_dir (e : Registry.registry_entry)
  : (Registry.link_status * Registry.link_plan) list =
  tool_link_specs ~bin_dir ~pi_ext_dir e
  |> List.map (fun spec ->
       let obs = observe_dest spec.lk_dest in
       let actual =
         match obs with
         | Registry.Dest_symlink { target; _ } -> Some target
         | Registry.Dest_file -> Some "<file>"
         | Registry.Dest_dir -> Some "<dir>"
         | Registry.Dest_missing -> None in
       let (st, plan) =
         Registry.inspect_and_plan ~force ~repo_root:e.re_root ~expected:spec.lk_expected obs in
       ({ Registry.ls_kind = spec.lk_kind;
          ls_dest = spec.lk_dest;
          ls_expected = spec.lk_expected;
          ls_actual = actual;
          ls_state = st }, plan))

let inspect_tool_skills ?global_home (e : Registry.registry_entry) : Registry.skill_status list =
  let home = Option.value global_home ~default:(Skills_io.global_home ()) in
  let dest_dirs =
    Skills.all_harnesses
    |> List.filter_map Skills.global_harness_target
    |> List.map (Filename.concat home)
    |> dedup_preserve_order in
  let lt = Tool_io.loaded_of_backpack ~name:e.re_name ~root:e.re_root e.re_backpack in
  let skill_names =
    match Tool_io.expected_skill_names lt with
    | Ok xs -> xs
    | Error _ -> [ e.re_name ] in
  skill_names
  |> List.concat_map (fun sk ->
       dest_dirs
       |> List.map (fun dir ->
            let dest = Filename.concat (Filename.concat dir sk) "SKILL.md" in
            let content_opt =
              if Skills_io.file_exists dest then
                try Some (Skills_io.read_file dest) with Sys_error _ -> None
              else None in
            { Registry.ss_skill = sk;
              ss_dest = dest;
              ss_state = Registry.classify_skill ~repo:e.re_name content_opt }))

let probe_tool_health (e : Registry.registry_entry) : Registry.probe_health =
  let bin = Registry.effective_bin_of_backpack e.re_backpack in
  let canon = canonical_bin_path ~root:e.re_root ~bin in
  if not (Tool_io.is_executable canon) then
    { Registry.ph_state = "unhealthy"; ph_status = None; ph_exit_code = None;
      ph_detail = Printf.sprintf "canonical binary not executable: %s" canon }
  else
    match Tool_io.run_probe_timeout ~timeout_s:probe_timeout_s ~bin:canon ~args:[ "health" ] () with
    | Error msg ->
        { Registry.ph_state = "unhealthy"; ph_status = None; ph_exit_code = None; ph_detail = msg }
    | Ok (exit_code, stdout) ->
        (match Tool.validate_probe_response ~exit_code ~stdout with
         | Error (st, msg) ->
             { Registry.ph_state = "unhealthy"; ph_status = st; ph_exit_code = Some exit_code; ph_detail = msg }
         | Ok (st, data) ->
             (match Tool.validate_health_data data with
              | Ok detail ->
                  { Registry.ph_state = "ok"; ph_status = Some st; ph_exit_code = Some exit_code; ph_detail = detail }
              | Error msg ->
                  { Registry.ph_state = "unhealthy"; ph_status = Some st; ph_exit_code = Some exit_code; ph_detail = msg }))

(* ---------- 2B Service env builder ---------- *)

let service_env_overrides ~(repo : string) ~(target : Backpack.deploy_target)
    ~ref_tag ~commit_sha ~decider ~triggered_by =
  let canonical =
    [
      ("BP3_DEPLOY_REPO", repo);
      ("BP3_DEPLOY_TARGET", target.dt_name);
      ("BP3_DEPLOY_DECIDER", decider);
      ("BP3_DEPLOY_TRIGGERED_BY", triggered_by);
    ]
    @ (match commit_sha with
       | Some sha -> [ ("BP3_DEPLOY_COMMIT", sha); ("BP3_DEPLOY_SHA", sha) ]
       | None -> [])
    @ (match ref_tag with
       | Some r ->
           ("BP3_DEPLOY_REF", r)
           :: (match target.dt_ref_env with Some k -> [ (k, r) ] | None -> [])
       | None -> []) in
  (* Merge canonical AFTER target.env so canonical keys win; target.env already forbids PATH. *)
  let canonical_keys = List.map fst canonical in
  let filtered_target_env =
    List.filter (fun (k, _) -> not (List.mem k canonical_keys)) target.dt_env in
  let unset_keys =
    match ref_tag with
    | Some _ -> []
    | None ->
        "BP3_DEPLOY_REF"
        :: (match target.dt_ref_env with Some k -> [ k ] | None -> []) in
  (filtered_target_env @ canonical, unset_keys)

let probe_service_health ~(e : Registry.registry_entry) ~(dt : Backpack.deploy_target)
    ~(latest_row : Registry.deployment_row option) : Registry.probe_health =
  match dt.dt_verify_cmd with
  | None ->
      { Registry.ph_state = "unconfigured"; ph_status = None; ph_exit_code = None;
        ph_detail = "no verify_cmd configured" }
  | Some cmd ->
      let ref_tag = Option.bind latest_row (fun r -> r.dr_ref_tag) in
      let commit_sha = Option.bind latest_row (fun r -> r.dr_commit_sha) in
      let (overrides, unset_keys) =
        service_env_overrides ~repo:e.re_name ~target:dt ~ref_tag ~commit_sha
          ~decider:(current_decider ()) ~triggered_by:"registry_status_probe" in
      (match run_argv_timeout ~timeout_s:probe_timeout_s ~overrides ~unset_keys
               ~cwd:e.re_root ~argv:cmd () with
       | Error msg ->
           { Registry.ph_state = "unhealthy"; ph_status = None; ph_exit_code = None; ph_detail = msg }
       | Ok (0, out) ->
           { Registry.ph_state = "ok"; ph_status = None; ph_exit_code = Some 0;
             ph_detail = (if out = "" then "verify_cmd exited 0" else out) }
       | Ok (rc, out) ->
           { Registry.ph_state = "unhealthy"; ph_status = None; ph_exit_code = Some rc;
             ph_detail = (if out = "" then Printf.sprintf "verify_cmd exited %d" rc else out) })

(* ---------- Read-only operations: list, find, status, history ---------- *)

let run_list ?db_path ?entry_type () : (Registry.registry_entry list, cli_err) result =
  let+ all = load_all_entries ?db_path () in
  Registry.filter_by_type entry_type all

let find_match_of_entry ?db_path ~bdir ~pdir ~match_kind (e : Registry.registry_entry)
  : Registry.find_match =
  let has_tool = List.mem Registry.Type_tool e.re_types in
  if has_tool then
    let bin = Registry.effective_bin_of_backpack e.re_backpack in
    let links = inspect_tool_links ~force:false ~bin_dir:bdir ~pi_ext_dir:pdir e |> List.map fst in
    let wired = List.for_all (fun (l : Registry.link_status) -> l.ls_state = Registry.Link_ok) links in
    let state =
      if wired then "ok"
      else
        match List.find_opt (fun (l : Registry.link_status) -> l.ls_state <> Registry.Link_ok) links with
        | Some l -> Registry.link_state_to_string l.ls_state
        | None -> "missing" in
    let bin_resolved =
      if wired then Some (Filename.concat bdir (bin_link_name ~bin))
      else
        let canon = canonical_bin_path ~root:e.re_root ~bin in
        if Tool_io.is_executable canon then Some canon else None in
    {
      Registry.fm_name = e.re_name;
      fm_types = e.re_types;
      fm_state = state;
      fm_wired = wired;
      fm_bin = Some bin;
      fm_bin_resolved = bin_resolved;
      fm_provides = e.re_provides;
      fm_summary = e.re_summary;
      fm_teach_cmd = Some ("bp3 tool teach " ^ e.re_name);
      fm_remediation_cmd = (if wired then None else Some ("bp3 registry up " ^ e.re_name));
      fm_match_kind = match_kind;
    }
  else
    let targets =
      match e.re_backpack.deployment with
      | Some dm -> dm.dm_targets
      | None -> [] in
    let states =
      List.map (fun (dt : Backpack.deploy_target) ->
        let latest = Registry_store.latest_by_target ?db_path ~repo_id:e.re_repo_id ~target:dt.dt_name () in
        (dt.dt_name, Registry.classify_service_state ~latest_row:latest ~latest_tag:None))
        targets in
    let wired = List.exists (fun (_, st) -> st = "ok") states in
    let state =
      match states with
      | (_, st) :: _ -> st
      | [] -> "ok" in
    let remediation_cmd =
      if wired then None
      else
        match targets with
        | dt :: _ -> Some (Printf.sprintf "bp3 registry up %s --target %s" e.re_name dt.dt_name)
        | [] -> None in
    {
      Registry.fm_name = e.re_name;
      fm_types = e.re_types;
      fm_state = state;
      fm_wired = wired;
      fm_bin = None;
      fm_bin_resolved = None;
      fm_provides = e.re_provides;
      fm_summary = e.re_summary;
      fm_teach_cmd = None;
      fm_remediation_cmd = remediation_cmd;
      fm_match_kind = match_kind;
    }

let run_find ?db_path ?bin_dir:bdir_opt ?pi_ext_dir:pdir_opt ?query ?provides ?entry_type ()
  : (Registry.find_match list, cli_err) result =
  let bdir = Option.value bdir_opt ~default:(bin_dir ()) in
  let pdir = Option.value pdir_opt ~default:(pi_ext_dir ()) in
  let+ all = load_all_entries ?db_path () in
  all
  |> Registry.filter_by_type entry_type
  |> List.filter_map (fun e ->
       Option.map
         (fun mk -> find_match_of_entry ?db_path ~bdir ~pdir ~match_kind:mk e)
         (Registry.match_entry ~query ~provides e))
  |> Registry.rank_find_matches

let compute_entry_base_status ?db_path ?global_home ~bdir ~pdir ~probe (e : Registry.registry_entry)
  : Registry.entry_status =
  let has_tool = List.mem Registry.Type_tool e.re_types in
  let has_service = List.mem Registry.Type_service e.re_types in
  let (tool_links, tool_skills, tool_health, tool_ok) =
    if not has_tool then (None, None, None, true)
    else
      let links = inspect_tool_links ~force:false ~bin_dir:bdir ~pi_ext_dir:pdir e |> List.map fst in
      let skills = inspect_tool_skills ?global_home e in
      let health = if probe then Some (probe_tool_health e) else None in
      let links_ok = List.for_all (fun (l : Registry.link_status) -> l.ls_state = Registry.Link_ok) links in
      let skills_ok = List.for_all (fun (s : Registry.skill_status) -> s.ss_state = Registry.Skill_ok) skills in
      let health_ok =
        match health with
        | None -> true
        | Some h -> h.ph_state = "ok" in
      (Some links, Some skills, health, links_ok && skills_ok && health_ok) in
  let (service_targets, service_ok) =
    if not has_service then (None, true)
    else
      let targets =
        match e.re_backpack.deployment with
        | Some dm -> dm.dm_targets
        | None -> [] in
      let latest_tag = git_latest_tag ~root:e.re_root in
      let sts =
        List.map (fun (dt : Backpack.deploy_target) ->
          let latest_row =
            Registry_store.latest_by_target ?db_path ~repo_id:e.re_repo_id ~target:dt.dt_name () in
          let state = Registry.classify_service_state ~latest_row ~latest_tag in
          let health = if probe then Some (probe_service_health ~e ~dt ~latest_row) else None in
          {
            Registry.sts_target = dt.dt_name;
            sts_kind = Backpack.target_kind_to_string dt.dt_kind;
            sts_state = state;
            sts_deployed_ref = Option.bind latest_row (fun r -> r.dr_ref_tag);
            sts_deployed_sha = Option.bind latest_row (fun r -> r.dr_commit_sha);
            sts_latest_tag = latest_tag;
            sts_deployed_at = Option.map (fun r -> r.Registry.dr_created_at) latest_row;
            sts_health = health;
          })
          targets in
      let ok =
        List.for_all (fun (s : Registry.service_target_status) ->
          s.sts_state = "ok"
          && match s.sts_health with
             | None -> true
             | Some h -> h.ph_state = "ok" || h.ph_state = "unconfigured")
          sts in
      (Some sts, ok) in
  {
    Registry.es_name = e.re_name;
    es_root = e.re_root;
    es_lifecycle = e.re_lifecycle;
    es_types = e.re_types;
    es_ok = tool_ok && service_ok;
    es_tool_links = tool_links;
    es_tool_skills = tool_skills;
    es_tool_health = tool_health;
    es_service_targets = service_targets;
    es_requires = None;
  }

let run_status ?db_path ?bin_dir:bdir_opt ?pi_ext_dir:pdir_opt ?global_home
    ?(names = []) ?entry_type ~probe ()
  : (string * string * Registry.entry_status list, cli_err) result =
  let bdir = Option.value bdir_opt ~default:(bin_dir ()) in
  let pdir = Option.value pdir_opt ~default:(pi_ext_dir ()) in
  let* repos = list_repos_readonly ?db_path () in
  let* all_entries = load_all_entries ?db_path () in
  let* selected =
    if names = [] then Ok (Registry.filter_by_type entry_type all_entries)
    else
      let uniq = dedup_preserve_order names in
      let rec go acc = function
        | [] -> Ok (List.rev acc)
        | n :: rest ->
            let* e = lookup_named_entry ?db_path ~repos n in
            go (e :: acc) rest in
      let+ es = go [] uniq in
      Registry.filter_by_type entry_type es in
  (* Base status of every provider in the fleet (used for requires[] satisfaction). *)
  let provider_health_by_name =
    all_entries
    |> List.filter (fun (e : Registry.registry_entry) -> e.re_provides <> [])
    |> List.map (fun e ->
         let st = compute_entry_base_status ?db_path ?global_home ~bdir ~pdir ~probe:false e in
         (e.re_name, (e.re_provides, st.es_ok))) in
  let attach_requires (e : Registry.registry_entry) (st : Registry.entry_status) =
    if e.re_requires = [] then st
    else
      let reqs =
        List.map (fun cap ->
          let healthy_providers =
            provider_health_by_name
            |> List.filter_map (fun (pname, (caps, is_ok)) ->
                 if is_ok && List.mem cap caps then Some pname else None) in
          { Registry.rs_capability = cap;
            rs_ok = healthy_providers <> [];
            rs_providers = healthy_providers })
          e.re_requires in
      let reqs_ok = List.for_all (fun (r : Registry.require_status) -> r.rs_ok) reqs in
      { st with es_requires = Some reqs; es_ok = st.es_ok && reqs_ok } in
  let statuses =
    List.map (fun e ->
      compute_entry_base_status ?db_path ?global_home ~bdir ~pdir ~probe e
      |> attach_requires e)
      selected in
  Ok (bdir, pdir, statuses)

let run_history ?db_path ?repo_name ?target ?(last = 20) ()
  : (Registry.deployment_row list, cli_err) result =
  try Ok (Registry_store.list_history ?db_path ?repo_name ?target ~last ())
  with Db.Error (code, json) ->
    let detail = Yojson.Safe.to_string json in
    cli_error Names.e_db_error (`Assoc [ ("detail", json_str detail) ])
      ("Failed to read deployment history: " ^ detail) code

(* ---------- Mutating operations: up, rollback, on_release ---------- *)

type up_opts = {
  uo_names : string list;
  uo_all : bool;
  uo_entry_type : Registry.entry_type option;
  uo_target : string option;
  uo_ref : string option;
  uo_build : bool;
  uo_force : bool;
  uo_harnesses : string list;
  uo_no_check : bool;
  uo_dry_run : bool;
  uo_triggered_by : string;
  uo_decider : string;
}

type target_choice =
  | Choice_tool of Registry.registry_entry
  | Choice_service of Registry.registry_entry * Backpack.deploy_target

let resolve_entry_target ~entry_type ~target_opt (e : Registry.registry_entry)
  : (target_choice, cli_err) result =
  let has_tool = List.mem Registry.Type_tool e.re_types in
  let svc_targets =
    match e.re_backpack.deployment with
    | Some dm -> dm.dm_targets
    | None -> [] in
  let avail_names () =
    String.concat ", " (List.map (fun (t : Registry.target_summary) -> t.ts_name) e.re_targets) in
  match target_opt with
  | Some "local_tool" ->
      if has_tool then Ok (Choice_tool e)
      else
        cli_error Names.e_not_found
          (`Assoc [ ("repo", json_str e.re_name); ("target", json_str "local_tool") ])
          (Printf.sprintf "Repo %S does not declare domain \"llm-tool\" (available targets: %s)."
             e.re_name (avail_names ())) 2
  | Some t ->
      (match List.find_opt (fun (dt : Backpack.deploy_target) -> dt.dt_name = t) svc_targets with
       | Some dt -> Ok (Choice_service (e, dt))
       | None ->
           cli_error Names.e_not_found
             (`Assoc [ ("repo", json_str e.re_name); ("target", json_str t) ])
             (Printf.sprintf "Target %S not found in %S (available targets: %s)."
                t e.re_name (avail_names ())) 2)
  | None ->
      (match entry_type with
       | Some Registry.Type_tool ->
           if has_tool then Ok (Choice_tool e)
           else
             cli_error Names.e_not_found
               (`Assoc [ ("repo", json_str e.re_name); ("type", json_str "tool") ])
               (Printf.sprintf "Repo %S is not a tool repo." e.re_name) 2
       | Some Registry.Type_service ->
           (match svc_targets with
            | [ dt ] -> Ok (Choice_service (e, dt))
            | [] ->
                cli_error Names.e_not_found
                  (`Assoc [ ("repo", json_str e.re_name); ("type", json_str "service") ])
                  (Printf.sprintf "Repo %S declares no service deployment targets." e.re_name) 2
            | _ ->
                cli_usage
                  (Printf.sprintf "repo %S has multiple service targets (%s); pass --target <t>"
                     e.re_name (avail_names ())))
       | None ->
           (match has_tool, svc_targets with
            | true, [] -> Ok (Choice_tool e)
            | false, [ dt ] -> Ok (Choice_service (e, dt))
            | false, [] ->
                cli_error Names.e_not_found
                  (`Assoc [ ("repo", json_str e.re_name) ])
                  (Printf.sprintf "Repo %S has no deployable tool or service targets." e.re_name) 2
            | _ ->
                cli_usage
                  (Printf.sprintf "repo %S has multiple targets (%s); pass --target <t> or --type tool"
                     e.re_name (avail_names ()))))

let record_deployment_safe ?db_path ~repo_id ~target ~kind ~ref_tag ~commit_sha
    ~status ~exit_code ~triggered_by ~detail () : (int, cli_err) result =
  try
    Ok
      (Registry_store.record ?db_path ~repo_id ~target ~kind ~ref_tag ~commit_sha
         ~status ~exit_code ~triggered_by ~detail ())
  with Db.Error (code, json) ->
    let msg = Yojson.Safe.to_string json in
    cli_error Names.e_db_error (`Assoc [ ("detail", json_str msg) ])
      ("Failed to record deployment: " ^ msg) code

let up_one_tool ?db_path ?bin_dir:bdir_opt ?pi_ext_dir:pdir_opt ?global_home
    ~(opts : up_opts) (e : Registry.registry_entry)
  : (Registry.up_result, cli_err) result =
  let bdir = Option.value bdir_opt ~default:(bin_dir ()) in
  let pdir = Option.value pdir_opt ~default:(pi_ext_dir ()) in
  let cfg = e.re_backpack in
  let bin = Registry.effective_bin_of_backpack cfg in
  let canon_bin = canonical_bin_path ~root:e.re_root ~bin in
  let build_cmd = Option.bind cfg.tool (fun tm -> tm.tm_build) in
  let pi_ext_rel = Option.bind cfg.tool (fun tm -> tm.tm_pi_extension) in
  (* Pre-check pi_extension dir if declared *)
  let* () =
    match pi_ext_rel with
    | None -> Ok ()
    | Some rel ->
        let abs = Filename.concat e.re_root rel in
        if not (Skills_io.is_dir abs) then
          cli_error Names.e_not_found
            (`Assoc [ ("repo", json_str e.re_name); ("pi_extension", json_str rel) ])
            (Printf.sprintf "Declared tool.pi_extension directory not found: %s" abs) 2
        else if not (is_valid_pi_extension_dir abs) then
          cli_error Names.e_invalid_config
            (`Assoc [ ("repo", json_str e.re_name); ("pi_extension", json_str rel) ])
            (Printf.sprintf "Declared tool.pi_extension %s lacks index.ts, index.js, or package.json" abs) 1
        else Ok () in
  (* Plan ALL links fail-fast before mutating anything *)
  let planned = inspect_tool_links ~force:opts.uo_force ~bin_dir:bdir ~pi_ext_dir:pdir e in
  let first_refusal =
    List.find_map (fun (ls, plan) ->
      match plan with
      | Registry.Link_refuse reason -> Some (ls, reason)
      | _ -> None) planned in
  let* () =
    match first_refusal with
    | Some (ls, reason) ->
        cli_error Names.e_protected_file
          (`Assoc [ ("repo", json_str e.re_name); ("dest", json_str ls.ls_dest); ("detail", json_str reason) ])
          (Printf.sprintf "Refusing to link %s -> %s: %s" ls.ls_dest ls.ls_expected reason) 1
    | None -> Ok () in
  if opts.uo_dry_run then
    let plan_json =
      `Assoc [
        ("build_cmd", match (if opts.uo_build then build_cmd else None) with
           | Some cmd -> `List (List.map (fun s -> `String s) cmd)
           | None -> `Null);
        ("links", `List (List.map (fun (ls, _) -> Registry.link_status_to_json ls) planned));
        ("harnesses", `List (List.map (fun s -> `String s) opts.uo_harnesses));
        ("check", `Bool (not opts.uo_no_check));
      ] in
    Ok {
      Registry.ur_name = e.re_name;
      ur_target = "local_tool";
      ur_kind = "local_tool";
      ur_ok = true;
      ur_built = Some false;
      ur_links = Some (List.map fst planned);
      ur_skills_installed = None;
      ur_skills_skipped = None;
      ur_check = None;
      ur_exit_code = Some 0;
      ur_deployment_id = None;
      ur_status = "dry_run";
      ur_detail = Some "dry-run plan (zero subprocesses, zero mutations)";
      ur_dry_run_plan = Some plan_json;
    }
  else
    let commit_sha = git_head_sha ~root:e.re_root in
    let ref_tag = Option.bind commit_sha (fun c -> git_exact_tag_at ~root:e.re_root ~commit:c) in
    (* 1. Optional zero-shell build step *)
    let* built_res =
      match opts.uo_build, build_cmd with
      | true, Some cmd ->
          (match run_argv_timeout ~cwd:e.re_root ~argv:cmd () with
           | Ok (0, _) -> Ok (Ok true)
           | Ok (rc, out) ->
               let detail = if out = "" then Printf.sprintf "build exited %d" rc else out in
               Ok (Error (rc, detail))
           | Error msg -> Ok (Error (1, msg)))
      | _ -> Ok (Ok false) in
    match built_res with
    | Error (rc, detail) ->
        let* dep_id =
          record_deployment_safe ?db_path ~repo_id:e.re_repo_id ~target:"local_tool"
            ~kind:"local_tool" ~ref_tag ~commit_sha ~status:"failed" ~exit_code:rc
            ~triggered_by:opts.uo_triggered_by ~detail () in
        Ok {
          Registry.ur_name = e.re_name;
          ur_target = "local_tool";
          ur_kind = "local_tool";
          ur_ok = false;
          ur_built = Some false;
          ur_links = None;
          ur_skills_installed = None;
          ur_skills_skipped = None;
          ur_check = None;
          ur_exit_code = Some rc;
          ur_deployment_id = Some dep_id;
          ur_status = "failed";
          ur_detail = Some (Names.e_build_failed ^ ": " ^ detail);
          ur_dry_run_plan = None;
        }
    | Ok built ->
        (* 2. Verify canonical binary exists & is executable *)
        if not (Tool_io.is_executable canon_bin) then
          cli_error Names.e_not_found
            (`Assoc [ ("repo", json_str e.re_name); ("bin", json_str canon_bin) ])
            (Printf.sprintf "Canonical tool binary not found or not executable: %s (pass --build if tool.build is declared)." canon_bin)
            2
        else
          (* 3. Atomically create/replace planned symlinks *)
          let* () =
            result_iter (fun (ls, plan) ->
              match plan with
              | Registry.Link_skip -> Ok ()
              | Registry.Link_create | Registry.Link_replace ->
                  atomic_symlink ~target:ls.Registry.ls_expected ~dest:ls.ls_dest
              | Registry.Link_refuse reason ->
                  cli_error Names.e_protected_file
                    (`Assoc [ ("dest", json_str ls.ls_dest) ]) reason 1)
              planned in
          let post_links =
            inspect_tool_links ~force:opts.uo_force ~bin_dir:bdir ~pi_ext_dir:pdir e
            |> List.map fst in
          (* 4. Re-resolve loaded_tool after build & install skills via Tool_io *)
          let lt =
            let base = Tool_io.loaded_of_backpack ~name:e.re_name ~root:e.re_root cfg in
            { base with lt_bin_resolved = Some canon_bin } in
          let* (installed, skipped) = Tool_io.run_install ?global_home ~harnesses:opts.uo_harnesses [ lt ] in
          (* 5. Optional 4/4 HTTP conformance check via Tool_io *)
          let (check_opt, check_ok, detail) =
            if opts.uo_no_check then (None, true, "linked & skills installed (check skipped)")
            else
              let report = Tool_io.check_one lt in
              let d =
                if report.cr_ok then "linked, skills installed, 4/4 check passed"
                else
                  let failed =
                    report.cr_checks
                    |> List.filter_map (fun (ci : Tool.check_item) ->
                         if ci.ci_ok then None else Some (ci.ci_name ^ ": " ^ ci.ci_detail)) in
                  "tool check failed: " ^ String.concat "; " failed in
              (Some report, report.cr_ok, d) in
          let status = if check_ok then "ok" else "failed" in
          let exit_code = if check_ok then 0 else 1 in
          let* dep_id =
            record_deployment_safe ?db_path ~repo_id:e.re_repo_id ~target:"local_tool"
              ~kind:"local_tool" ~ref_tag ~commit_sha ~status ~exit_code
              ~triggered_by:opts.uo_triggered_by ~detail () in
          Ok {
            Registry.ur_name = e.re_name;
            ur_target = "local_tool";
            ur_kind = "local_tool";
            ur_ok = check_ok;
            ur_built = Some built;
            ur_links = Some post_links;
            ur_skills_installed = Some installed;
            ur_skills_skipped = Some skipped;
            ur_check = check_opt;
            ur_exit_code = Some exit_code;
            ur_deployment_id = Some dep_id;
            ur_status = status;
            ur_detail = Some detail;
            ur_dry_run_plan = None;
          }

let up_one_service ?db_path ~(opts : up_opts) (e : Registry.registry_entry)
    (dt : Backpack.deploy_target) : (Registry.up_result, cli_err) result =
  let kind_str = Backpack.target_kind_to_string dt.dt_kind in
  (* 1. Lifecycle gate *)
  let* () =
    match Registry.check_gate ~lifecycle:e.re_lifecycle ~decider:opts.uo_decider dt with
    | Ok () -> Ok ()
    | Error (code, msg) ->
        cli_error code
          (`Assoc [ ("repo", json_str e.re_name); ("target", json_str dt.dt_name);
                    ("lifecycle", json_str (Backpack.lifecycle_to_string e.re_lifecycle)) ])
          msg 1 in
  (* 2. Resolve ref_tag + commit_sha (zero subprocesses on --dry-run) *)
  let* (ref_tag, commit_sha) =
    if opts.uo_dry_run then Ok (opts.uo_ref, None)
    else
      match opts.uo_ref with
      | Some r ->
          let+ sha = git_resolve_ref ~root:e.re_root ~ref_str:r in
          (Some r, Some sha)
      | None ->
          let sha_opt = git_head_sha ~root:e.re_root in
          let tag_opt = Option.bind sha_opt (fun c -> git_exact_tag_at ~root:e.re_root ~commit:c) in
          Ok (tag_opt, sha_opt) in
  (* 3. Verified promote_from check *)
  let source_latest =
    Option.bind dt.dt_promote_from (fun src ->
      Registry_store.latest_by_target ?db_path ~repo_id:e.re_repo_id ~target:src ()) in
  let* () =
    match Registry.check_promote ~force:opts.uo_force ~target:dt ~ref_tag ~commit_sha source_latest with
    | Ok () -> Ok ()
    | Error (code, msg) ->
        cli_error code
          (`Assoc [ ("repo", json_str e.re_name); ("target", json_str dt.dt_name);
                    ("promote_from", json_str (Option.value ~default:"" dt.dt_promote_from)) ])
          msg 1 in
  let (overrides, unset_keys) =
    service_env_overrides ~repo:e.re_name ~target:dt ~ref_tag ~commit_sha
      ~decider:opts.uo_decider ~triggered_by:opts.uo_triggered_by in
  (* 4. Pure dry-run plan (zero subprocesses, zero DB writes) *)
  if opts.uo_dry_run then
    let plan_json =
      `Assoc [
        ("cwd", `String e.re_root);
        ("deploy_cmd", `List (List.map (fun s -> `String s) dt.dt_deploy_cmd));
        ("verify_cmd", match dt.dt_verify_cmd with
           | Some cmd -> `List (List.map (fun s -> `String s) cmd)
           | None -> `Null);
        ("ref_tag", match ref_tag with Some r -> `String r | None -> `Null);
        ("commit_sha", match commit_sha with Some c -> `String c | None -> `Null);
        ("env", `Assoc (List.map (fun (k, v) -> (k, `String v)) overrides));
      ] in
    Ok {
      Registry.ur_name = e.re_name;
      ur_target = dt.dt_name;
      ur_kind = kind_str;
      ur_ok = true;
      ur_built = None;
      ur_links = None;
      ur_skills_installed = None;
      ur_skills_skipped = None;
      ur_check = None;
      ur_exit_code = Some 0;
      ur_deployment_id = None;
      ur_status = "dry_run";
      ur_detail = Some "dry-run plan (zero subprocesses, zero DB writes)";
      ur_dry_run_plan = Some plan_json;
    }
  else
    (* 5. Execute deploy_cmd + optional verify_cmd *)
    let (ok, rc, detail) =
      match run_argv_timeout ~overrides ~unset_keys ~cwd:e.re_root ~argv:dt.dt_deploy_cmd () with
      | Error msg -> (false, 1, Names.e_deploy_failed ^ ": " ^ msg)
      | Ok (0, deploy_out) ->
          (match dt.dt_verify_cmd with
           | None ->
               (true, 0, if deploy_out = "" then "deploy_cmd exited 0" else deploy_out)
           | Some vcmd ->
               (match run_argv_timeout ~overrides ~unset_keys ~cwd:e.re_root ~argv:vcmd () with
                | Ok (0, vout) ->
                    (true, 0, if vout = "" then "deploy_cmd + verify_cmd exited 0" else vout)
                | Ok (vrc, vout) ->
                    let d = if vout = "" then Printf.sprintf "verify_cmd exited %d" vrc else "verify failed: " ^ vout in
                    (false, vrc, Names.e_deploy_failed ^ ": " ^ d)
                | Error msg -> (false, 1, Names.e_deploy_failed ^ ": verify failed: " ^ msg)))
      | Ok (drc, dout) ->
          let d = if dout = "" then Printf.sprintf "deploy_cmd exited %d" drc else dout in
          (false, drc, Names.e_deploy_failed ^ ": " ^ d) in
    let status = if ok then "ok" else "failed" in
    let* dep_id =
      record_deployment_safe ?db_path ~repo_id:e.re_repo_id ~target:dt.dt_name
        ~kind:kind_str ~ref_tag ~commit_sha ~status ~exit_code:rc
        ~triggered_by:opts.uo_triggered_by ~detail () in
    Ok {
      Registry.ur_name = e.re_name;
      ur_target = dt.dt_name;
      ur_kind = kind_str;
      ur_ok = ok;
      ur_built = None;
      ur_links = None;
      ur_skills_installed = None;
      ur_skills_skipped = None;
      ur_check = None;
      ur_exit_code = Some rc;
      ur_deployment_id = Some dep_id;
      ur_status = status;
      ur_detail = Some detail;
      ur_dry_run_plan = None;
    }

let run_up ?db_path ?bin_dir:bdir_opt ?pi_ext_dir:pdir_opt ?global_home ~(opts : up_opts) ()
  : (Registry.up_result list, cli_err) result =
  if opts.uo_all && opts.uo_names <> [] then
    cli_usage "cannot combine --all with explicit <name>... arguments"
  else if (not opts.uo_all) && opts.uo_names = [] then
    cli_usage "pass <name>... or --all"
  else if opts.uo_all && opts.uo_entry_type = Some Registry.Type_service && opts.uo_target = None then
    cli_usage "--all --type service requires --target <t>"
  else
    let* repos = list_repos_readonly ?db_path () in
    let* choices =
      if opts.uo_all then
        let* all = load_all_entries ?db_path () in
        let filtered =
          all
          |> Registry.filter_by_type opts.uo_entry_type
          |> (match opts.uo_target with
              | None -> Fun.id
              | Some t ->
                  List.filter (fun (e : Registry.registry_entry) ->
                    List.exists (fun (ts : Registry.target_summary) -> ts.ts_name = t) e.re_targets)) in
        let rec resolve acc = function
          | [] -> Ok (List.rev acc)
          | e :: rest ->
              let* c = resolve_entry_target ~entry_type:opts.uo_entry_type ~target_opt:opts.uo_target e in
              resolve (c :: acc) rest in
        resolve [] filtered
      else
        let uniq = dedup_preserve_order opts.uo_names in
        let rec resolve acc = function
          | [] -> Ok (List.rev acc)
          | n :: rest ->
              let* e = lookup_named_entry ?db_path ~repos n in
              let* c = resolve_entry_target ~entry_type:opts.uo_entry_type ~target_opt:opts.uo_target e in
              resolve (c :: acc) rest in
        resolve [] uniq in
    let multi = List.length choices > 1 in
    let exec_choice = function
      | Choice_tool e -> up_one_tool ?db_path ?bin_dir:bdir_opt ?pi_ext_dir:pdir_opt ?global_home ~opts e
      | Choice_service (e, dt) -> up_one_service ?db_path ~opts e dt in
    let target_meta = function
      | Choice_tool e -> (e.re_name, "local_tool", "local_tool")
      | Choice_service (e, dt) -> (e.re_name, dt.dt_name, Backpack.target_kind_to_string dt.dt_kind) in
    let rec run_all acc = function
      | [] -> Ok (List.rev acc)
      | ch :: rest ->
          (match exec_choice ch with
           | Ok res -> run_all (res :: acc) rest
           | Error err when multi ->
               let (name, target, kind) = target_meta ch in
               let failed_res = {
                 Registry.ur_name = name;
                 ur_target = target;
                 ur_kind = kind;
                 ur_ok = false;
                 ur_built = None;
                 ur_links = None;
                 ur_skills_installed = None;
                 ur_skills_skipped = None;
                 ur_check = None;
                 ur_exit_code = Some err.ce_exit;
                 ur_deployment_id = None;
                 ur_status = "failed";
                 ur_detail = Some (err.ce_code ^ ": " ^ err.ce_guidance);
                 ur_dry_run_plan = None;
               } in
               run_all (failed_res :: acc) rest
           | Error _ as err -> err) in
    run_all [] choices

let run_rollback ?db_path ~name ~target ~to_ref ~dry_run ~decider ()
  : (Registry.rollback_result, cli_err) result =
  let* repos = list_repos_readonly ?db_path () in
  let* e = lookup_named_entry ?db_path ~repos name in
  let svc_targets =
    match e.re_backpack.deployment with
    | Some dm -> dm.dm_targets
    | None -> [] in
  let* dt =
    match List.find_opt (fun (t : Backpack.deploy_target) -> t.dt_name = target) svc_targets with
    | Some dt -> Ok dt
    | None ->
        cli_error Names.e_not_found
          (`Assoc [ ("repo", json_str name); ("target", json_str target) ])
          (Printf.sprintf "Service target %S not found in %S." target name) 2 in
  let* rb_cmd =
    match dt.dt_rollback_cmd with
    | Some cmd -> Ok cmd
    | None ->
        cli_error Names.e_deploy_failed
          (`Assoc [ ("repo", json_str name); ("target", json_str target) ])
          (Printf.sprintf "Target %S in %S does not declare rollback_cmd." target name) 1 in
  let* () =
    match Registry.check_gate ~lifecycle:e.re_lifecycle ~decider dt with
    | Ok () -> Ok ()
    | Error (code, msg) ->
        cli_error code
          (`Assoc [ ("repo", json_str name); ("target", json_str target);
                    ("lifecycle", json_str (Backpack.lifecycle_to_string e.re_lifecycle)) ])
          msg 1 in
  let commit_sha =
    if dry_run then None
    else
      match to_ref with
      | Some r ->
          (match git_resolve_ref ~root:e.re_root ~ref_str:r with
           | Ok sha -> Some sha
           | Error _ -> None)
      | None -> None in
  let (overrides, unset_keys) =
    service_env_overrides ~repo:e.re_name ~target:dt ~ref_tag:to_ref ~commit_sha
      ~decider ~triggered_by:"registry_rollback" in
  let kind_str = Backpack.target_kind_to_string dt.dt_kind in
  if dry_run then
    let plan_json =
      `Assoc [
        ("cwd", `String e.re_root);
        ("rollback_cmd", `List (List.map (fun s -> `String s) rb_cmd));
        ("verify_cmd", match dt.dt_verify_cmd with
           | Some cmd -> `List (List.map (fun s -> `String s) cmd)
           | None -> `Null);
        ("ref_tag", match to_ref with Some r -> `String r | None -> `Null);
        ("env", `Assoc (List.map (fun (k, v) -> (k, `String v)) overrides));
        ("unset_env", `List (List.map (fun s -> `String s) unset_keys));
      ] in
    Ok {
      Registry.rr_name = name;
      rr_target = target;
      rr_ref = to_ref;
      rr_ok = true;
      rr_dry_run = true;
      rr_status = "dry_run";
      rr_deployment_id = None;
      rr_exit_code = 0;
      rr_detail = "dry-run plan (zero subprocesses, zero DB writes)";
      rr_dry_run_plan = Some plan_json;
    }
  else
    let (ok, rc, detail) =
      match run_argv_timeout ~overrides ~unset_keys ~cwd:e.re_root ~argv:rb_cmd () with
      | Error msg -> (false, 1, Names.e_deploy_failed ^ ": " ^ msg)
      | Ok (0, rb_out) ->
          (match dt.dt_verify_cmd with
           | None ->
               (true, 0, if rb_out = "" then "rollback_cmd exited 0" else rb_out)
           | Some vcmd ->
               (match run_argv_timeout ~overrides ~unset_keys ~cwd:e.re_root ~argv:vcmd () with
                | Ok (0, vout) ->
                    (true, 0, if vout = "" then "rollback_cmd + verify_cmd exited 0" else vout)
                | Ok (vrc, vout) ->
                    let d = if vout = "" then Printf.sprintf "verify_cmd exited %d" vrc else "verify failed: " ^ vout in
                    (false, vrc, Names.e_deploy_failed ^ ": " ^ d)
                | Error msg -> (false, 1, Names.e_deploy_failed ^ ": verify failed: " ^ msg)))
      | Ok (rrc, rout) ->
          let d = if rout = "" then Printf.sprintf "rollback_cmd exited %d" rrc else rout in
          (false, rrc, Names.e_deploy_failed ^ ": " ^ d) in
    let status = if ok then "rolled_back" else "failed" in
    let* dep_id =
      record_deployment_safe ?db_path ~repo_id:e.re_repo_id ~target
        ~kind:kind_str ~ref_tag:to_ref ~commit_sha ~status ~exit_code:rc
        ~triggered_by:"registry_rollback" ~detail () in
    Ok {
      Registry.rr_name = name;
      rr_target = target;
      rr_ref = to_ref;
      rr_ok = ok;
      rr_dry_run = false;
      rr_status = status;
      rr_deployment_id = Some dep_id;
      rr_exit_code = rc;
      rr_detail = detail;
      rr_dry_run_plan = None;
    }

(* ---------- Unified post-tag release hook (wired in mvp.5) ---------- *)

type release_deploy_summary = {
  rds_status : string; (* "ok" | "failed" | "skipped" *)
  rds_deployments : Yojson.Safe.t list;
  rds_retry_commands : string list;
  rds_detail : string option;
}

let ensure_repo_record ?db_path ~install_root (cfg : Backpack.t) : (int * string, cli_err) result =
  let canon_root = Repo_store.canon install_root in
  try
    let r =
      Db.with_db ?path:db_path (fun db ->
          match Repo_store.find_by_path_in db canon_root with
          | Some existing -> existing
          | None ->
              let mode = Repo_store.detect_mode canon_root in
              let ts = Db.now_ts () in
              Db.with_tx_immediate db (fun db ->
                  Repo_store.upsert_in db ~root_path:canon_root ~mode ~name:cfg.repo ~ts ())) in
    Ok (r.repo_id, r.name)
  with Db.Error (code, json) ->
    let msg = Yojson.Safe.to_string json in
    cli_error Names.e_db_error (`Assoc [ ("detail", json_str msg) ])
      ("Failed to resolve repo record for release deploy: " ^ msg) code

let run_on_release ?db_path ~install_root ~tag ~commit ~decider ()
  : (release_deploy_summary, cli_err) result =
  match Backpack.load_opt install_root with
  | Error detail ->
      cli_error Names.e_invalid_config
        (`Assoc [ ("file", json_str Layout.manifest_file); ("detail", json_str detail) ])
        ("Invalid " ^ Layout.manifest_file ^ ": " ^ detail) 1
  | Ok None ->
      Ok { rds_status = "skipped"; rds_deployments = []; rds_retry_commands = []; rds_detail = None }
  | Ok (Some cfg) ->
      let has_tool = Backpack.has_domain Backpack.Llm_tool cfg in
      let on_release_services =
        match cfg.deployment with
        | None -> []
        | Some dm ->
            List.filter (fun (dt : Backpack.deploy_target) -> dt.dt_trigger = Backpack.On_release)
              dm.dm_targets in
      if (not has_tool) && on_release_services = [] then
        Ok { rds_status = "skipped"; rds_deployments = []; rds_retry_commands = []; rds_detail = None }
      else
        let* (repo_id, repo_name) = ensure_repo_record ?db_path ~install_root cfg in
        let summary = summary_for_repo ~expected_repo:cfg.repo install_root in
        match Registry.entry_of_backpack ~repo_id ~name:repo_name ~root:install_root ~summary cfg with
        | None ->
            Ok { rds_status = "skipped"; rds_deployments = []; rds_retry_commands = []; rds_detail = None }
        | Some e ->
            let base_opts = {
              uo_names = [ repo_name ];
              uo_all = false;
              uo_entry_type = None;
              uo_target = None;
              uo_ref = Some tag;
              uo_build = (Option.bind cfg.tool (fun tm -> tm.tm_build) <> None);
              uo_force = false;
              uo_harnesses = Skills.all_harnesses;
              uo_no_check = false;
              uo_dry_run = false;
              uo_triggered_by = "bp3_release";
              uo_decider = decider;
            } in
            let _ = commit in
            let run_step (deps_acc, retries_acc, fail_details) = function
              | Choice_tool ent ->
                  (match up_one_tool ?db_path ~opts:base_opts ent with
                   | Ok ur ->
                       let j = Registry.up_result_to_json ur in
                       if ur.ur_ok then (j :: deps_acc, retries_acc, fail_details)
                       else
                         let retry = Printf.sprintf "bp3 registry up %s --target local_tool" repo_name in
                         let d = Option.value ~default:"tool rollout failed" ur.ur_detail in
                         (j :: deps_acc, retry :: retries_acc, d :: fail_details)
                   | Error err ->
                       let ur = {
                         Registry.ur_name = repo_name;
                         ur_target = "local_tool";
                         ur_kind = "local_tool";
                         ur_ok = false;
                         ur_built = None;
                         ur_links = None;
                         ur_skills_installed = None;
                         ur_skills_skipped = None;
                         ur_check = None;
                         ur_exit_code = Some err.ce_exit;
                         ur_deployment_id = None;
                         ur_status = "failed";
                         ur_detail = Some (err.ce_code ^ ": " ^ err.ce_guidance);
                         ur_dry_run_plan = None;
                       } in
                       let retry = Printf.sprintf "bp3 registry up %s --target local_tool" repo_name in
                       (Registry.up_result_to_json ur :: deps_acc, retry :: retries_acc, err.ce_guidance :: fail_details))
              | Choice_service (ent, dt) ->
                  (match up_one_service ?db_path ~opts:base_opts ent dt with
                   | Ok ur ->
                       let j = Registry.up_result_to_json ur in
                       if ur.ur_ok then (j :: deps_acc, retries_acc, fail_details)
                       else
                         let retry = Printf.sprintf "bp3 registry up %s --target %s --ref %s" repo_name dt.dt_name tag in
                         let d = Option.value ~default:"service rollout failed" ur.ur_detail in
                         (j :: deps_acc, retry :: retries_acc, d :: fail_details)
                   | Error err ->
                       let ur = {
                         Registry.ur_name = repo_name;
                         ur_target = dt.dt_name;
                         ur_kind = Backpack.target_kind_to_string dt.dt_kind;
                         ur_ok = false;
                         ur_built = None;
                         ur_links = None;
                         ur_skills_installed = None;
                         ur_skills_skipped = None;
                         ur_check = None;
                         ur_exit_code = Some err.ce_exit;
                         ur_deployment_id = None;
                         ur_status = "failed";
                         ur_detail = Some (err.ce_code ^ ": " ^ err.ce_guidance);
                         ur_dry_run_plan = None;
                       } in
                       let retry = Printf.sprintf "bp3 registry up %s --target %s --ref %s" repo_name dt.dt_name tag in
                       (Registry.up_result_to_json ur :: deps_acc, retry :: retries_acc, err.ce_guidance :: fail_details)) in
            let steps =
              (if has_tool then [ Choice_tool e ] else [])
              @ List.map (fun dt -> Choice_service (e, dt)) on_release_services in
            let (deps_rev, retries_rev, fails_rev) =
              List.fold_left run_step ([], [], []) steps in
            let deps = List.rev deps_rev in
            let retries = List.rev retries_rev in
            let fails = List.rev fails_rev in
            let rds_status = if fails = [] then "ok" else "failed" in
            let rds_detail = if fails = [] then None else Some (String.concat "; " fails) in
            Ok { rds_status; rds_deployments = deps; rds_retry_commands = retries; rds_detail }
