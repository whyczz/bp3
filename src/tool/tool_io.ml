(* tool_io — thin filesystem, Repo_store, and timeout-bounded subprocess I/O
   for `bp3 tool list|teach|install|check`.
   Uses Unix.create_process (zero shell) with stderr routed to /dev/null,
   256KB stdout cap, 5s Unix.select timeout, EINTR-retrying waitpid, and
   explicit Unix_error / Sys_error matching. *)

open Gitx
open Syntax.Result_syntax

type loaded_tool = {
  lt_name : string;
  lt_root : string;
  lt_backpack : Backpack.t;
  lt_bin : string;
  lt_bin_resolved : string option;
  lt_skill_path : string option;
  lt_skills_dir : string option;
  lt_context : (Context_spec.t option, string list) result;
}

let default_probe_timeout_s = 5.0
let max_probe_stdout_bytes = 262144 (* 256 KB *)

let probe_timeout_s () =
  match Sys.getenv_opt "BP3_TOOL_PROBE_TIMEOUT_S" with
  | Some raw ->
      (match float_of_string_opt (String.trim raw) with
       | Some v when v > 0.0 && v <= 60.0 -> v
       | _ -> default_probe_timeout_s)
  | None -> default_probe_timeout_s

(* ---------- binary resolution (<root>/bin/<bin> > PATH) ---------- *)

let is_executable p =
  try
    let st = Unix.stat p in
    st.Unix.st_kind = Unix.S_REG
    && (try Unix.access p [ Unix.X_OK ]; true with Unix.Unix_error _ -> false)
  with Unix.Unix_error _ -> false

let resolve_binary ~root ~bin =
  if String.contains bin '/' then
    let candidate = Filename.concat root bin in
    if is_executable candidate then Some candidate else None
  else
    let repo_bin = Filename.concat (Filename.concat root "bin") bin in
    if is_executable repo_bin then Some repo_bin
    else
      let path_env = Option.value (Sys.getenv_opt "PATH") ~default:"" in
      String.split_on_char ':' path_env
      |> List.find_map (fun dir ->
           if dir = "" then None
           else
             let full = Filename.concat dir bin in
             if is_executable full then Some full else None)

(* ---------- stderr-safe, timeout-bounded, zero-shell subprocess probe ---------- *)

let run_probe_timeout ?timeout_s ?(max_bytes = max_probe_stdout_bytes) ~bin ~args ()
  : (int * string, string) result =
  let timeout = Option.value timeout_s ~default:(probe_timeout_s ()) in
  let argv = bin :: args in
  let cmd_label = String.concat " " argv in
  match
    Gitx.run_argv_timeout
      ~stderr_mode:`Discard ~cap_mode:(`Abort max_bytes)
      ~timeout_s:timeout argv
  with
  | `Ok (code, out, _err) -> Ok (code, out)
  | `Timeout ->
      Error (Printf.sprintf "probe `%s` timed out after %.1fs" cmd_label timeout)
  | `Overflow max_b ->
      Error (Printf.sprintf "probe `%s` stdout exceeded %d byte cap" cmd_label max_b)
  | `Io_err m ->
      Error (Printf.sprintf "probe `%s` read error: %s" cmd_label m)
  | `Spawn_error m ->
      Error (Printf.sprintf "failed to exec %s: %s" cmd_label m)
  | `Signaled s ->
      Error (Printf.sprintf "probe `%s` terminated by signal %d" cmd_label s)
  | `Stopped s ->
      Error (Printf.sprintf "probe `%s` stopped by signal %d" cmd_label s)

(* ---------- Repo_store live catalog & target loading ---------- *)

let list_repos_readonly () : (Repo_store.repo list, cli_err) result =
  let db_path = Db.resolve_path () in
  if db_path <> ":memory:" && not (Sys.file_exists db_path) then Ok []
  else
    try Ok (Repo_store.list ())
    with Db.Error (code, json) ->
      let detail = Yojson.Safe.to_string json in
      cli_error Names.e_db_error (`Assoc [ ("detail", json_str detail) ])
        ("Failed to read repo registry: " ^ detail) code

let loaded_of_backpack ~name ~root (cfg : Backpack.t) : loaded_tool =
  let bin =
    match cfg.tool with
    | Some { tm_bin = Some b; _ } -> b
    | _ -> name in
  let skill_path = Option.bind cfg.tool (fun tm -> tm.tm_skill) in
  let skills_dir = Option.bind cfg.tool (fun tm -> tm.tm_skills_dir) in
  let bin_resolved = resolve_binary ~root ~bin in
  let context = Context_spec.load_opt ~expected_repo:cfg.repo root in
  {
    lt_name = name;
    lt_root = root;
    lt_backpack = cfg;
    lt_bin = bin;
    lt_bin_resolved = bin_resolved;
    lt_skill_path = skill_path;
    lt_skills_dir = skills_dir;
    lt_context = context;
  }

let summary_of_loaded (lt : loaded_tool) =
  match lt.lt_context with
  | Ok (Some doc) -> doc.Context_spec.summary
  | _ -> ""

let invariants_of_loaded (lt : loaded_tool) =
  match lt.lt_context with
  | Ok (Some doc) -> doc.Context_spec.terms.tc_invariants
  | _ -> []

let catalog_entry_of_loaded (lt : loaded_tool) : Tool.catalog_entry =
  {
    Tool.ce_name = lt.lt_name;
    ce_root = lt.lt_root;
    ce_lifecycle = lt.lt_backpack.lifecycle;
    ce_domains = lt.lt_backpack.domains;
    ce_bin = lt.lt_bin;
    ce_bin_resolved = lt.lt_bin_resolved;
    ce_summary = summary_of_loaded lt;
    ce_skill_path = lt.lt_skill_path;
  }

let load_catalog () : (Tool.catalog_entry list, cli_err) result =
  let+ repos = list_repos_readonly () in
  repos
  |> List.filter_map (fun (r : Repo_store.repo) ->
       if not (Skills_io.is_dir r.root_path) then None
       else
         match Backpack.load_opt r.root_path with
         | Ok (Some cfg) when Backpack.has_domain Backpack.Llm_tool cfg ->
             Some (catalog_entry_of_loaded (loaded_of_backpack ~name:r.name ~root:r.root_path cfg))
         | _ -> None)

let lookup_registered_tool ~repos name : (loaded_tool, cli_err) result =
  match List.find_opt (fun (r : Repo_store.repo) -> r.name = name) repos with
  | None -> cli_not_found "llm-tool" name
  | Some r ->
      if not (Skills_io.is_dir r.root_path) then
        cli_not_found "llm-tool repo path" r.root_path
      else
        match Backpack.load_opt r.root_path with
        | Error detail ->
            cli_error Names.e_invalid_config
              (`Assoc [ ("tool", json_str name); ("file", json_str Layout.manifest_file); ("detail", json_str detail) ])
              ("Invalid " ^ Layout.manifest_file ^ " for " ^ name ^ ": " ^ detail) 1
        | Ok None ->
            cli_error Names.e_not_found
              (`Assoc [ ("tool", json_str name); ("reason", json_str "backpack.json missing") ])
              (Printf.sprintf "Repo %S does not include domain \"llm-tool\" (backpack.json missing)." name) 2
        | Ok (Some cfg) when not (Backpack.has_domain Backpack.Llm_tool cfg) ->
            cli_error Names.e_not_found
              (`Assoc [ ("tool", json_str name); ("reason", json_str "llm-tool domain not declared") ])
              (Printf.sprintf "Repo %S does not include domain \"llm-tool\" in backpack.json." name) 2
        | Ok (Some cfg) ->
            Ok (loaded_of_backpack ~name:r.name ~root:r.root_path cfg)

let cwd_git_root_opt () =
  let base =
    match Sys.getenv_opt "BP3_ROOT" with
    | Some p when String.trim p <> "" -> p
    | _ -> Sys.getcwd () in
  Skills_io.git_toplevel base

let dedup_preserve_order xs =
  let rec go seen acc = function
    | [] -> List.rev acc
    | x :: rest ->
        if List.mem x seen then go seen acc rest
        else go (x :: seen) (x :: acc) rest in
  go [] [] xs

let load_named_tools ~repos names : (loaded_tool list, cli_err) result =
  let unique = dedup_preserve_order names in
  let rec go acc = function
    | [] -> Ok (List.rev acc)
    | n :: rest ->
        let* lt = lookup_registered_tool ~repos n in
        go (lt :: acc) rest in
  go [] unique

let resolve_targets ~mode explicit_names : (loaded_tool list, cli_err) result =
  if explicit_names <> [] then
    let* repos = list_repos_readonly () in
    load_named_tools ~repos explicit_names
  else
    match cwd_git_root_opt () with
    | None ->
        cli_usage
          "pass <tool>... or run inside a git repo declaring uses_tools (or including llm-tool domain for check)"
    | Some root ->
        (match Backpack.load_opt root with
         | Error detail ->
             cli_error Names.e_invalid_config
               (`Assoc [ ("file", json_str Layout.manifest_file); ("detail", json_str detail) ])
               ("Invalid " ^ Layout.manifest_file ^ ": " ^ detail) 1
         | Ok None ->
             cli_usage "no tools specified and backpack.json not found in current repo"
         | Ok (Some cfg) ->
             if cfg.uses_tools <> [] then
               let* repos = list_repos_readonly () in
               load_named_tools ~repos cfg.uses_tools
             else if mode = `Check && Backpack.has_domain Backpack.Llm_tool cfg then
               Ok [ loaded_of_backpack ~name:cfg.repo ~root cfg ]
             else
               cli_usage
                 "no tools specified and backpack.json declares no uses_tools (pass <tool>... explicitly)")

(* ---------- teach, check, install operations ---------- *)

let probe_schema_opt (lt : loaded_tool) =
  match lt.lt_bin_resolved with
  | None -> None
  | Some bin ->
      (match run_probe_timeout ~bin ~args:[ "schema" ] () with
       | Error _ -> None
       | Ok (exit_code, stdout) ->
           (match Tool.validate_probe_response ~exit_code ~stdout with
            | Error _ -> None
            | Ok (_status, data) -> Result.to_option (Tool.parse_schema_doc data)))

let teach_one ~offline (lt : loaded_tool) : Tool.teach_result =
  let schema_opt = if offline then None else probe_schema_opt lt in
  let summary =
    let s = summary_of_loaded lt in
    if s <> "" then s else Printf.sprintf "%s CLI plugin (domain: llm-tool)." lt.lt_name in
  let invariants = invariants_of_loaded lt in
  let (tr_source, tr_card) =
    Tool.render_teach_card ~name:lt.lt_name ~bin:lt.lt_bin ~summary ~invariants ~schema_opt in
  { Tool.tr_name = lt.lt_name; tr_bin = lt.lt_bin; tr_source; tr_card }

let run_teach ~offline tools =
  List.map (teach_one ~offline) tools

let probe_decode ~name ~args ~decode (lt : loaded_tool) =
  match lt.lt_bin_resolved with
  | None ->
      ({ Tool.ci_name = name; ci_ok = false; ci_status = None;
         ci_detail = "skipped: binary not found" }, None)
  | Some bin ->
      (match run_probe_timeout ~bin ~args () with
       | Error msg ->
           ({ Tool.ci_name = name; ci_ok = false; ci_status = None; ci_detail = msg }, None)
       | Ok (exit_code, stdout) ->
           (match Tool.validate_probe_response ~exit_code ~stdout with
            | Error (st, msg) ->
                ({ Tool.ci_name = name; ci_ok = false; ci_status = st; ci_detail = msg }, None)
            | Ok (st, data) ->
                (match decode data with
                 | Ok (detail, parsed) ->
                     ({ Tool.ci_name = name; ci_ok = true; ci_status = Some st; ci_detail = detail },
                      Some parsed)
                 | Error msg ->
                     ({ Tool.ci_name = name; ci_ok = false; ci_status = Some st; ci_detail = msg },
                      None))))

let check_one ?expected_version (lt : loaded_tool) : Tool.check_report =
  let expected_norm =
    Option.bind expected_version (fun raw ->
      let n = Tool.normalize_version raw in
      if n = "" then None else Some n) in
  let binary_item =
    match lt.lt_bin_resolved with
    | Some p -> { Tool.ci_name = "binary"; ci_ok = true; ci_status = None; ci_detail = p }
    | None ->
        { Tool.ci_name = "binary"; ci_ok = false; ci_status = None;
          ci_detail = Printf.sprintf "binary %S not found in <repo>/bin or PATH" lt.lt_bin } in
  let (raw_health_item, health_doc_opt) =
    probe_decode ~name:"health" ~args:[ "health" ]
      ~decode:(fun data ->
        Result.map (fun hd -> (Tool.format_health_doc hd, hd)) (Tool.parse_health_doc data))
      lt in
  let health_item =
    match raw_health_item.ci_ok, health_doc_opt, expected_norm with
    | true, Some hd, Some exp when not (Tool.versions_equal exp hd.Tool.hd_version) ->
        { raw_health_item with
          ci_ok = false;
          ci_detail =
            Printf.sprintf "version mismatch: health reports %s, expected %s"
              hd.Tool.hd_version exp }
    | _ -> raw_health_item in
  let (raw_schema_item, schema_doc_opt) =
    probe_decode ~name:"schema" ~args:[ "schema" ]
      ~decode:(fun data ->
        Result.map
          (fun (sd : Tool.schema_doc) ->
            (Printf.sprintf "v%s (%d verbs, %d error_codes)"
               sd.sd_version (List.length sd.sd_verbs) (List.length sd.sd_error_codes),
             sd))
          (Tool.parse_schema_doc data))
      lt in
  let schema_item =
    match raw_schema_item.ci_ok, schema_doc_opt with
    | true, Some sd ->
        (match expected_norm with
         | Some exp when not (Tool.versions_equal exp sd.Tool.sd_version) ->
             { raw_schema_item with
               ci_ok = false;
               ci_detail =
                 Printf.sprintf "version mismatch: schema reports %s, expected %s"
                   sd.Tool.sd_version exp }
         | _ ->
             (match health_doc_opt with
              | Some hd when not (Tool.versions_equal hd.Tool.hd_version sd.Tool.sd_version) ->
                  { raw_schema_item with
                    ci_ok = false;
                    ci_detail =
                      Printf.sprintf "version mismatch: schema reports %s != health %s"
                        sd.Tool.sd_version hd.Tool.hd_version }
              | _ -> raw_schema_item))
    | _ -> raw_schema_item in
  let context_item =
    match lt.lt_context with
    | Ok (Some doc) ->
        let detail =
          Printf.sprintf "valid (%d terms, %d invariants)"
            (List.length doc.terms.tc_terms) (List.length doc.terms.tc_invariants) in
        { Tool.ci_name = "context"; ci_ok = true; ci_status = None; ci_detail = detail }
    | Ok None ->
        { Tool.ci_name = "context"; ci_ok = false; ci_status = None;
          ci_detail = Layout.repo_context_file ^ " missing" }
    | Error es ->
        { Tool.ci_name = "context"; ci_ok = false; ci_status = None;
          ci_detail = String.concat "; " es } in
  let checks = [ binary_item; health_item; schema_item; context_item ] in
  let cr_ok = List.for_all (fun (ci : Tool.check_item) -> ci.ci_ok) checks in
  { Tool.cr_name = lt.lt_name; cr_bin = lt.lt_bin; cr_ok; cr_checks = checks }

let run_check tools =
  List.map (fun lt -> check_one lt) tools

let write_skill_atomic ~dest ~content : (unit, cli_err) result =
  try
    Util.mkdir_p (Filename.dirname dest);
    Util.write_file_atomic dest content;
    Ok ()
  with
  | Sys_error m ->
      cli_error Names.e_io (`Assoc [ ("path", json_str dest) ])
        ("Failed to write tool skill " ^ dest ^ ": " ^ m) 1
  | Unix.Unix_error (e, fn, _) ->
      cli_error Names.e_io (`Assoc [ ("path", json_str dest) ])
        (Printf.sprintf "Failed to write tool skill %s (%s: %s)" dest fn (Unix.error_message e)) 1

let has_yaml_frontmatter_str text =
  match String.split_on_char '\n' text with
  | "---" :: rest -> List.exists (fun l -> l = "---") rest
  | _ -> false

let render_dir_skill ~repo ~skill_name ~summary ~raw =
  let body =
    if has_yaml_frontmatter_str raw then raw
    else
      Printf.sprintf "---\nname: %s\ndescription: %s\n---\n\n%s\n"
        skill_name (Tool.yaml_quote_single_line summary) (String.trim raw) in
  Tool.render_teach_skill ~name:repo ~description:summary ~body

let discover_skills_dir ~root rel : ((string * string) list, cli_err) result =
  let abs_dir = Filename.concat root rel in
  if not (Skills_io.is_dir abs_dir) then
    cli_not_found "tool.skills_dir" rel
  else
    let found =
      Skills_io.readdir_sorted abs_dir
      |> List.filter_map (fun entry ->
           let sub = Filename.concat abs_dir entry in
           let smd = Filename.concat sub "SKILL.md" in
           if Skills_io.is_dir sub && Skills_io.file_exists smd then Some (entry, smd)
           else None) in
    if found = [] then
      cli_not_found "tool.skills_dir SKILL.md" rel
    else Ok found

let expected_skill_names (lt : loaded_tool) : (string list, cli_err) result =
  match lt.lt_skills_dir with
  | Some rel ->
      let+ items = discover_skills_dir ~root:lt.lt_root rel in
      List.map fst items
  | None -> Ok [ lt.lt_name ]

let skill_entries_for (lt : loaded_tool) : ((string * string) list, cli_err) result =
  let summary =
    let s = summary_of_loaded lt in
    if s <> "" then s else Printf.sprintf "Use the %s CLI plugin (%s)." lt.lt_name lt.lt_bin in
  match lt.lt_skills_dir, lt.lt_skill_path with
  | Some rel, _ ->
      let* items = discover_skills_dir ~root:lt.lt_root rel in
      let rec go acc = function
        | [] -> Ok (List.rev acc)
        | (skill_name, abs_file) :: rest ->
            let* raw = read_file_r abs_file in
            let rendered = render_dir_skill ~repo:lt.lt_name ~skill_name ~summary ~raw in
            go ((skill_name, rendered) :: acc) rest in
      go [] items
  | None, Some rel ->
      let abs = Filename.concat lt.lt_root rel in
      if not (Skills_io.file_exists abs) then
        cli_not_found "tool.skill" rel
      else
        let+ raw = read_file_r abs in
        [ (lt.lt_name, Tool.render_teach_skill ~name:lt.lt_name ~description:summary ~body:raw) ]
  | None, None ->
      let tr = teach_one ~offline:false lt in
      Ok [ (lt.lt_name, Tool.render_teach_skill ~name:lt.lt_name ~description:summary ~body:tr.tr_card) ]

let owned_by_tool_repo ~repo text =
  let prefix = Printf.sprintf "%s for %s." Tool.tool_marker_prefix repo in
  String.split_on_char '\n' text
  |> List.exists (String.starts_with ~prefix)

let run_install ?global_home ~harnesses tools : (string list * string list, cli_err) result =
  let home = Option.value global_home ~default:(Skills_io.global_home ()) in
  let dest_dirs =
    harnesses
    |> List.filter_map Skills.global_harness_target
    |> List.map (Filename.concat home)
    |> dedup_preserve_order in
  let rec prepare_plan acc = function
    | [] -> Ok (List.rev acc)
    | (lt : loaded_tool) :: rest ->
        let* entries = skill_entries_for lt in
        let rec check_entries e_acc = function
          | [] -> Ok e_acc
          | (skill_name, rendered) :: e_rest ->
              let rec check_dirs d_acc = function
                | [] -> Ok d_acc
                | dir :: d_rest ->
                    let dest = Filename.concat (Filename.concat dir skill_name) "SKILL.md" in
                    if Skills_io.file_exists dest then
                      let* existing = read_file_r dest in
                      if not (owned_by_tool_repo ~repo:lt.lt_name existing) then
                        let why =
                          if Tool.has_tool_generated_marker existing then
                            Printf.sprintf
                              "Refusing to overwrite SKILL.md owned by another repo (expected marker for %s): %s"
                              lt.lt_name dest
                          else
                            "Refusing to overwrite unowned SKILL.md without `<!-- GENERATED by bp3 tool install` marker: "
                            ^ dest in
                        cli_error Names.e_protected_file
                          (`Assoc [ ("tool", json_str lt.lt_name); ("skill", json_str skill_name); ("path", json_str dest) ])
                          why 1
                      else if existing = rendered then
                        check_dirs ((`Skip dest) :: d_acc) d_rest
                      else
                        check_dirs ((`Write (dest, rendered)) :: d_acc) d_rest
                    else
                      check_dirs ((`Write (dest, rendered)) :: d_acc) d_rest in
              let* ops = check_dirs [] dest_dirs in
              check_entries (List.rev_append ops e_acc) e_rest in
        let* ops = check_entries [] entries in
        prepare_plan (List.rev_append ops acc) rest in
  let* ops = prepare_plan [] tools in
  let rec apply installed skipped = function
    | [] -> Ok (List.rev installed, List.rev skipped)
    | `Skip dest :: rest -> apply installed (dest :: skipped) rest
    | `Write (dest, content) :: rest ->
        let* () = write_skill_atomic ~dest ~content in
        apply (dest :: installed) skipped rest in
  apply [] [] ops
