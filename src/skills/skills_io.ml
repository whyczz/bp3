(* skills_io — filesystem, git, and Repo_store I/O for `bp3 skills` / `bp3 init`. *)

let getenv_nonempty name =
  match Sys.getenv_opt name with
  | Some s when s <> "" -> Some s
  | _ -> None

let is_dir p =
  try Sys.is_directory p with Sys_error _ -> false

let file_exists p =
  Sys.file_exists p && not (is_dir p)

let unlink_best_effort path =
  try Unix.unlink path with Unix.Unix_error _ -> ()

let rmdir_if_empty path =
  try Unix.rmdir path with Unix.Unix_error _ -> ()

let readdir_sorted dir =
  try Array.to_list (Sys.readdir dir) |> List.sort String.compare
  with Sys_error _ -> []

let rec mkdir_p path =
  if path = "" || path = "/" || path = "." || is_dir path then ()
  else begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let rec rm_rf path =
  if not (Sys.file_exists path) then ()
  else
    let is_d =
      try (Unix.lstat path).Unix.st_kind = Unix.S_DIR
      with Unix.Unix_error _ -> false in
    if is_d then begin
      (try Array.iter (fun name -> rm_rf (Filename.concat path name)) (Sys.readdir path)
       with Sys_error _ -> ());
      rmdir_if_empty path
    end else
      unlink_best_effort path

let read_file path =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr ic)
    (fun () ->
      let n = in_channel_length ic in
      really_input_string ic n)

let read_file_or_empty path =
  try read_file path with Sys_error _ | End_of_file -> ""

let write_file path content =
  mkdir_p (Filename.dirname path);
  let oc = open_out_bin path in
  output_string oc content;
  close_out oc

let write_json_atomic dest json =
  let dir = Filename.dirname dest in
  mkdir_p dir;
  let tmp = Printf.sprintf "%s/.%s.%d.tmp" dir (Filename.basename dest) (Unix.getpid ()) in
  let body = Yojson.Safe.pretty_to_string json ^ "\n" in
  let oc = open_out_bin tmp in
  output_string oc body;
  close_out oc;
  Unix.rename tmp dest

let read_json_object_file path =
  if not (Sys.file_exists path) then Ok (`Assoc [])
  else
    try
      let raw = read_file path in
      match Yojson.Safe.from_string raw with
      | `Assoc _ as obj -> Ok obj
      | _ -> Error ("invalid JSON object in " ^ path)
    with Sys_error _ | Yojson.Json_error _ -> Error ("invalid JSON object in " ^ path)

let git_toplevel dir =
  let (out, code) = Gitx.run_capture [ "git"; "-C"; dir; "rev-parse"; "--show-toplevel" ] in
  let s = String.trim out in
  if code = 0 && s <> "" then Some s else None

let is_git_repo dir =
  let (_, code) = Gitx.run_capture [ "git"; "-C"; dir; "rev-parse"; "--git-common-dir" ] in
  code = 0

let repo_mode target =
  let (_, code) =
    Gitx.run_capture [ "git"; "-C"; target; "ls-files"; "--error-unmatch"; "--"; Layout.engine_src; "bin/bp3" ] in
  if code = 0 then "self" else "host"

let global_home () =
  match getenv_nonempty "BP3_GLOBAL_HOME" with
  | Some h -> h
  | None -> Option.value (getenv_nonempty "HOME") ~default:"."

let exe_root () =
  let real = try Unix.realpath Sys.executable_name with Unix.Unix_error _ -> Sys.executable_name in
  let dir = Filename.dirname real in
  if Filename.basename dir = "bin" then Filename.dirname dir
  else
    (* _build/default/src/quest/main.exe -> walk up until repo root (skills/ + bin/bp3) *)
    let rec walk d n =
      if n <= 0 then dir
      else if is_dir (Filename.concat d "skills") && file_exists (Filename.concat d "bin/bp3") then d
      else
        let parent = Filename.dirname d in
        if parent = d then dir else walk parent (n - 1) in
    walk dir 8

type resolved_paths = {
  self_root : string option;
  share_dir : string;
  src_dir : string;
  completions_dir : string;
  pi_ext_dir : string;
}

let resolve_paths () =
  let self_root = getenv_nonempty "BP3_SELF_ROOT" in
  let base_root = match self_root with Some r -> r | None -> exe_root () in
  let share_dir = match getenv_nonempty "BP3_SHARE_DIR" with
    | Some d -> d
    | None -> Filename.concat base_root "share/bp3" in
  let src_dir = match getenv_nonempty "BP3_SKILLS_DIR" with
    | Some d -> d
    | None ->
        let repo_skills = Filename.concat base_root "skills" in
        if is_dir repo_skills then repo_skills
        else Filename.concat share_dir "skills" in
  let completions_dir =
    let repo_comp = Filename.concat base_root "completions" in
    if is_dir repo_comp then repo_comp
    else Filename.concat share_dir "completions" in
  let pi_ext_dir = match getenv_nonempty "BP3_PI_EXT_DIR" with
    | Some d -> d
    | None ->
        let repo_ext = Filename.concat base_root "extensions/bp3" in
        if is_dir repo_ext then repo_ext
        else Filename.concat share_dir "extensions/bp3" in
  { self_root; share_dir; src_dir; completions_dir; pi_ext_dir }

let resolve_target_root paths =
  match getenv_nonempty "BP3_TARGET" with
  | Some t -> t
  | None ->
      let cwd = Sys.getcwd () in
      let cwd_top = git_toplevel cwd in
      let base_root = match paths.self_root with Some r -> r | None -> exe_root () in
      let src_top = git_toplevel base_root in
      let has_repo_skills = is_dir (Filename.concat base_root "skills") in
      if has_repo_skills && (src_top = None || cwd_top = src_top) then base_root
      else match cwd_top with
        | Some t -> t
        | None -> base_root

let current_release_tag paths =
  let release_file = Filename.concat paths.share_dir "RELEASE" in
  if not (file_exists release_file) then None
  else
    try
      match Yojson.Safe.from_string (read_file release_file) with
      | `Assoc kvs ->
          (match List.assoc_opt "tag" kvs with
           | Some (`String t) when t <> "" -> Some t
           | _ -> None)
      | _ -> None
    with Sys_error _ | Yojson.Json_error _ -> None

let validate_skills_dirs dirs =
  let validate_dir acc dir =
    if not (is_dir dir) then Error ("no SKILL.md files in " ^ dir)
    else
      let entries = readdir_sorted dir in
      let skill_files =
        List.filter_map
          (fun id ->
            let p = Filename.concat (Filename.concat dir id) "SKILL.md" in
            if file_exists p && not (is_dir p) then Some (id, p) else None)
          entries
      in
      if skill_files = [] then Error ("no SKILL.md files in " ^ dir)
      else
        List.fold_left
          (fun res (id, source) ->
            match res with
            | Error _ as e -> e
            | Ok count -> (
                let content =
                  try Ok (read_file source)
                  with Sys_error msg -> Error (source ^ ": " ^ msg)
                in
                match content with
                | Error _ as e -> e
                | Ok raw -> (
                    match Skills.validate_skill_md ~id raw with
                    | Ok () -> Ok (count + 1)
                    | Error msg -> Error (source ^ ": " ^ msg))))
          (Ok acc) skill_files
  in
  List.fold_left
    (fun res dir ->
      match res with
      | Error _ as e -> e
      | Ok acc -> validate_dir acc dir)
    (Ok 0) dirs

let install_one ~paths ~release_tag ~scope ~skill ~harness ~base =
  let target_dir =
    if scope = "global" then Option.get (Skills.global_harness_target harness)
    else Option.get (Skills.local_harness_target harness) in
  let dest_dir = Filename.concat (Filename.concat base target_dir) skill in
  let src_file = Filename.concat (Filename.concat paths.src_dir skill) "SKILL.md" in
  let rendered = Skills.render_skill ~skill ~harness ~release_tag (read_file src_file) in
  write_file (Filename.concat dest_dir "SKILL.md") rendered;
  Printf.printf "installed %s -> %s/%s/SKILL.md (%s, %s)\n%!" skill target_dir skill harness scope

let prune_stale_in ~base ~target_dir ~keep_skills =
  let parent = Filename.concat base target_dir in
  if not (is_dir parent) then ()
  else
    let entries = readdir_sorted parent in
    List.iter (fun name ->
        let dir = Filename.concat parent name in
        let smd = Filename.concat dir "SKILL.md" in
        if is_dir dir && file_exists smd && not (List.mem name keep_skills) then begin
          let text = read_file_or_empty smd in
          if Skills.has_generated_notice text then begin
            rm_rf dir;
            Printf.printf "pruned %s -> %s/%s (no longer in the skill set)\n%!" name target_dir name
          end
        end) entries

let deliver_completions paths =
  let comp_src = Filename.concat paths.completions_dir "_bp3" in
  let comp_bash_src = Filename.concat paths.completions_dir "bp3.bash" in
  if getenv_nonempty "BP3_SKIP_COMPLETIONS" = Some "1" || not (file_exists comp_src) then ()
  else
    let home = Option.value (getenv_nonempty "HOME") ~default:"." in
    let zdot = Option.value (getenv_nonempty "ZDOTDIR") ~default:home in
    let dest_opt = match getenv_nonempty "BP3_COMPLETIONS_DIR" with
      | Some d -> Some d
      | None ->
          List.find_opt is_dir [
            Filename.concat zdot ".zsh/completions";
            Filename.concat home ".zsh/completions";
            "/opt/homebrew/share/zsh/site-functions";
            "/usr/local/share/zsh/site-functions";
            Filename.concat home ".local/share/zsh/site-functions";
          ] in
    match dest_opt with
    | Some dest ->
        mkdir_p dest;
        write_file (Filename.concat dest "_bp3") (read_file comp_src);
        Printf.printf "installed _bp3 -> %s/_bp3\n%!" dest;
        Printf.printf "completion: source %s (bash)\n%!" comp_bash_src
    | None ->
        Printf.printf "completion: add %s to fpath (zsh: fpath=(%s $fpath); compinit) or source %s (bash)\n%!"
          paths.completions_dir paths.completions_dir comp_bash_src

let run_install argv =
  match Skills.parse_install_args argv with
  | Error msg ->
      Printf.eprintf "%s\n%!" msg;
      2
  | Ok { global_only; harnesses } ->
      let paths = resolve_paths () in
      let ghome = global_home () in
      let (target, mode) =
        if global_only then begin
          Printf.printf "mode: global (user-global CORE_SKILLS + hooks -> %s)\n%!" ghome;
          ("", "global")
        end else begin
          let t = resolve_target_root paths in
          let m = repo_mode t in
          Printf.printf "mode: %s (derived from %s: tracked %s + bin/bp3)\n%!" m t Layout.engine_src;
          (t, m)
        end in
      (* Preflight pure-OCaml frontmatter check before writing any file (0 forks). *)
      match validate_skills_dirs [ paths.src_dir ] with
      | Error msg ->
          Printf.eprintf "%s\n%!" msg;
          1
      | Ok count ->
        Printf.printf "skills check: ok (%d files)\n%!" count;
        let hook_cmd = Skills.hook_cmd_default in
        let plan_opt enabled path planner =
          if not enabled then Ok None
          else
            match read_json_object_file path with
            | Error e -> Error e
            | Ok existing ->
                (match planner existing with
                 | Ok v -> Ok (Some (path, v))
                 | Error e -> Error (e ^ " in " ^ path)) in
        let claude_path = Filename.concat ghome ".claude/settings.json" in
        let agy_path = Filename.concat ghome ".gemini/config/hooks.json" in
        let muse_path = Filename.concat ghome ".muse/hooks.json" in
        let pi_path = Filename.concat target ".pi/settings.json" in
        let plans_res =
          let ( let* ) = Result.bind in
          let* cp = plan_opt (List.mem "claude" harnesses) claude_path
              (Skills.plan_claude_hooks_merge ~hook_cmd ~include_post_llm:false) in
          let* ap = plan_opt (List.mem "agy" harnesses) agy_path
              (Skills.plan_agy_hooks_merge ~hook_cmd) in
          let* mp = plan_opt (List.mem "muse" harnesses) muse_path
              (Skills.plan_claude_hooks_merge ~hook_cmd ~include_post_llm:true) in
          let* pp = plan_opt ((not global_only) && mode = "self" && List.mem "pi" harnesses) pi_path
              (Skills.plan_pi_settings_merge ~dev_skills:Skills.dev_skills
                 ~drop_skills:(Skills.core_skills @ Skills.retired_skills)) in
          Ok (cp, ap, mp, pp) in
        match plans_res with
        | Error msg ->
            Printf.eprintf "%s\n%!" msg;
            1
        | Ok (claude_plan, agy_plan, muse_plan, pi_plan) ->
            let release_tag = current_release_tag paths in
            (* 1. Install global CORE_SKILLS and prune stale global generated dirs. *)
            List.iter (fun skill ->
                let src_file = Filename.concat (Filename.concat paths.src_dir skill) "SKILL.md" in
                if file_exists src_file then
                  List.iter (fun h ->
                      install_one ~paths ~release_tag ~scope:"global" ~skill ~harness:h ~base:ghome)
                    harnesses) Skills.core_skills;
            List.iter (fun h ->
                let td = Option.get (Skills.global_harness_target h) in
                prune_stale_in ~base:ghome ~target_dir:td ~keep_skills:Skills.core_skills)
              harnesses;
            (* 1b. Install first-party Pi extension when pi harness is selected. *)
            if List.mem "pi" harnesses
               && file_exists (Filename.concat paths.pi_ext_dir "package.json") then begin
              let dest_root = Filename.concat ghome Skills.pi_extension_target in
              List.iter (fun fname ->
                  let src = Filename.concat paths.pi_ext_dir fname in
                  if file_exists src then
                    write_file (Filename.concat dest_root fname) (read_file src))
                Skills.pi_extension_files;
              Printf.printf "installed pi extension -> %s\n%!" dest_root
            end;
            (* 2. Write non-clobbering global hooks atomically. *)
            List.iter (function
                | None -> ()
                | Some (p, j) ->
                    write_json_atomic p j;
                    Printf.printf "installed global hooks -> %s\n%!" p)
              [ claude_plan; agy_plan; muse_plan ];
            (* 3. Tracked DEV_SKILLS belong to the checkout, not the installed release. *)
            if (not global_only) && mode = "self" then begin
              List.iter (fun skill ->
                  let src_file = Filename.concat (Filename.concat paths.src_dir skill) "SKILL.md" in
                  if file_exists src_file then
                    List.iter (fun h ->
                        install_one ~paths ~release_tag:None ~scope:"local" ~skill ~harness:h ~base:target)
                      harnesses) Skills.dev_skills;
              List.iter (fun h ->
                  let td = Option.get (Skills.local_harness_target h) in
                  prune_stale_in ~base:target ~target_dir:td ~keep_skills:Skills.dev_skills)
                harnesses;
              (match pi_plan with
               | None -> ()
               | Some (p, j) -> write_json_atomic p j);
              List.iter (fun wf ->
                  let wf_path = Filename.concat (Filename.concat target Skills.workflows_dir) (wf ^ ".js") in
                  if file_exists wf_path then begin
                    unlink_best_effort wf_path;
                    Printf.printf "pruned %s -> %s/%s.js (retired workflow)\n%!" wf Skills.workflows_dir wf
                  end) Skills.retired_workflows;
              rmdir_if_empty (Filename.concat target Skills.workflows_dir)
            end;
            (* 4. Completions delivery (skipped on --global). *)
            if not global_only then deliver_completions paths;
            (* 5. Auto-register target git repo in bp3.sqlite (fail-fast, skipped on --global or ephemeral /tmp on default DB). *)
            if (not global_only) && is_git_repo target then
              try ignore (Repo_store.auto_register ~path:target ()); 0
              with Db.Error (code, json) ->
                Printf.eprintf "%s\n%!" (Yojson.Safe.to_string json);
                code
            else 0

let run_check argv =
  match Skills.parse_check_args argv with
  | Error msg ->
      Printf.eprintf "%s\n%!" msg;
      2
  | Ok (Skills.Frontmatter dirs) -> (
      match validate_skills_dirs dirs with
      | Ok count ->
          Printf.printf "skills check: ok (%d files)\n%!" count;
          0
      | Error msg ->
          Printf.eprintf "%s\n%!" msg;
          1)
  | Ok Skills.Freshness ->
      let paths = resolve_paths () in
      let ghome = global_home () in
      let target = resolve_target_root paths in
      let mode = repo_mode target in
      let release_tag = current_release_tag paths in
      let checked = ref 0 in
      let stale = ref [] in
      let check_one ~skill ~release_tag ~base ~rel_dir ~report_prefix =
        let src_path = Filename.concat (Filename.concat paths.src_dir skill) "SKILL.md" in
        if file_exists src_path then begin
          incr checked;
          let render_path = Filename.concat (Filename.concat (Filename.concat base rel_dir) skill) "SKILL.md" in
          let fresh =
            if not (file_exists render_path) then false
            else
              let src = read_file src_path in
              let rendered = read_file render_path in
              Skills.is_render_fresh ~skill ~release_tag ~src ~rendered in
          if not fresh then
            let render_ref =
              if report_prefix = "" then Printf.sprintf "%s/%s/SKILL.md" rel_dir skill
              else Printf.sprintf "%s/%s/%s/SKILL.md" report_prefix rel_dir skill in
            stale := (skill, render_ref, Printf.sprintf "skills/%s/SKILL.md" skill) :: !stale
        end in
      let existing_global =
        List.filter (fun d -> is_dir (Filename.concat ghome d)) Skills.global_skill_dirs in
      let g_dirs = if existing_global = [] then Skills.global_skill_dirs else existing_global in
      List.iter (fun d ->
          List.iter (fun skill ->
              check_one ~skill ~release_tag ~base:ghome ~rel_dir:d ~report_prefix:ghome)
            Skills.core_skills) g_dirs;
      if mode = "self" then begin
        let existing_local =
          List.filter (fun d -> is_dir (Filename.concat target d)) Skills.local_skill_dirs in
        let l_dirs = if existing_local = [] then Skills.local_skill_dirs else existing_local in
        List.iter (fun d ->
            List.iter (fun skill ->
                check_one ~skill ~release_tag:None ~base:target ~rel_dir:d ~report_prefix:"")
              Skills.dev_skills) l_dirs
      end;
      let stale_list = List.rev !stale in
      let verdict = Skills.check_verdict_json ~mode ~skills_checked:!checked ~stale:stale_list in
      print_endline (Yojson.Safe.to_string verdict);
      if stale_list = [] then 0 else 1

let run_prune_local argv =
  match Skills.parse_no_args argv with
  | Error msg ->
      Printf.eprintf "%s\n%!" msg;
      2
  | Ok () ->
      let paths = resolve_paths () in
      let target = resolve_target_root paths in
      let mode = repo_mode target in
      let keep_skills = if mode = "self" then Skills.dev_skills else [] in
      let pruned_skills = ref [] in
      let pruned_hooks = ref [] in
      List.iter (fun d ->
          let parent = Filename.concat target d in
          if is_dir parent then begin
            let entries = readdir_sorted parent in
            List.iter (fun name ->
                let dir = Filename.concat parent name in
                let smd = Filename.concat dir "SKILL.md" in
                if is_dir dir && file_exists smd && not (List.mem name keep_skills) then begin
                  let text = read_file_or_empty smd in
                  if Skills.has_generated_notice text then begin
                    rm_rf dir;
                    pruned_skills := (d ^ "/" ^ name) :: !pruned_skills
                  end
                end) entries;
            rmdir_if_empty parent
          end) Skills.local_skill_dirs;
      List.iter (fun wf ->
          let p = Filename.concat (Filename.concat target Skills.workflows_dir) (wf ^ ".js") in
          if file_exists p then unlink_best_effort p)
        Skills.retired_workflows;
      rmdir_if_empty (Filename.concat target Skills.workflows_dir);
      List.iter (fun hf ->
          let p = Filename.concat target hf in
          if file_exists p && Util.contains_sub (read_file_or_empty p) "bp3 q hooks" then begin
            unlink_best_effort p;
            pruned_hooks := hf :: !pruned_hooks;
            rmdir_if_empty (Filename.dirname p)
          end) [ ".claude/hooks.json"; ".muse/hooks.json" ];
      let agy_local = Filename.concat target ".agents/hooks.json" in
      (if file_exists agy_local then
         match read_json_object_file agy_local with
         | Ok (`Assoc kvs as obj) when List.mem_assoc "bp3" kvs ->
             (match Skills.plan_prune_agy_hooks obj with
              | Ok None ->
                  unlink_best_effort agy_local;
                  rmdir_if_empty (Filename.dirname agy_local);
                  pruned_hooks := ".agents/hooks.json" :: !pruned_hooks
              | Ok (Some v) ->
                  write_json_atomic agy_local v;
                  pruned_hooks := ".agents/hooks.json" :: !pruned_hooks
              | Error _ -> ())
         | _ -> ());
      let claude_local = Filename.concat target ".claude/settings.json" in
      (if file_exists claude_local && Util.contains_sub (read_file_or_empty claude_local) "bp3 q hooks" then
         match read_json_object_file claude_local with
         | Ok obj ->
             (match Skills.plan_prune_claude_settings obj with
              | Ok None ->
                  unlink_best_effort claude_local;
                  rmdir_if_empty (Filename.dirname claude_local);
                  pruned_hooks := ".claude/settings.json" :: !pruned_hooks
              | Ok (Some v) ->
                  write_json_atomic claude_local v;
                  pruned_hooks := ".claude/settings.json" :: !pruned_hooks
              | Error _ -> ())
         | Error _ -> ());
      let pi_local = Filename.concat target ".pi/settings.json" in
      (if file_exists pi_local then
         match read_json_object_file pi_local with
         | Ok (`Assoc kvs as obj) ->
             (match List.assoc_opt "skills" kvs with
              | Some (`List _) ->
                  let drop_skills =
                    if mode = "self" then Skills.core_skills @ Skills.retired_skills
                    else Skills.core_skills @ Skills.dev_skills @ Skills.retired_skills in
                  (match Skills.plan_prune_pi_settings ~drop_skills obj with
                   | Ok None ->
                       unlink_best_effort pi_local;
                       rmdir_if_empty (Filename.dirname pi_local)
                   | Ok (Some v) -> write_json_atomic pi_local v
                   | Error _ -> ())
              | _ -> ())
         | _ -> ());
      let verdict =
        Skills.prune_verdict_json ~mode
          ~pruned_skills:(List.rev !pruned_skills)
          ~pruned_hooks:(List.rev !pruned_hooks) in
      print_endline (Yojson.Safe.to_string verdict);
      0
