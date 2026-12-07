(* pass_io — thin CLI door & atomic brief-file edge for `bp3 pass list|render`.
   Uses linear Syntax.Result_syntax pipelines and explicit exception matching;
   writes sibling brief files strictly under <Worktree.repo_desks_dir ()>/briefs/passes/
   so git working trees stay clean. *)

open Gitx
open Syntax.Result_syntax

let help_pass =
  "bp3 pass - inspect and render cold planning middleware passes from backpack.json:\n\
  bp3 pass list [--format json|table]\n\
  bp3 pass render <quest|map|red-ink> --stage <entry|exit> [--quest <q> | --map <m>] [--intent <text>] [--force]\n\
  bp3 pass -h | --help\n\n\
Notes:\n\
  - Built-in lenses: codebase-spirit, external-sota, simplifier, red-chair.\n\
  - Custom repo lenses declare a safe repo-relative `prompt_file` in backpack.json#planning.passes.\n\
  - Brief files are written atomically under <repo_desks_dir>/briefs/passes/ with 3-line prompt_stubs.\n\
  - `--stage exit` and `red-ink` require explicit `--quest <q>` or `--map <m>` (`--intent` refused on exit).\n\n\
Exit codes:\n\
  0  ok\n\
  1  invalid config/concepts or I/O error (E_INVALID_CONFIG, E_INVALID_CONCEPTS, E_IO)\n\
  2  usage or target/prompt_file not found (E_USAGE, E_NOT_FOUND)\n"

let is_help = function "-h" | "--help" -> true | _ -> false

(* ---------- file helpers (explicit exception matching) ---------- *)

let read_file_r abs_path : (string, cli_err) result =
  if not (Sys.file_exists abs_path) || Sys.is_directory abs_path then
    cli_not_found "file" abs_path
  else
    try
      let ic = open_in_bin abs_path in
      Fun.protect ~finally:(fun () -> close_in ic)
        (fun () -> Ok (really_input_string ic (in_channel_length ic)))
    with Sys_error m ->
      cli_error Names.e_io (`Assoc [ ("path", json_str abs_path) ])
        ("Failed to read " ^ abs_path ^ ": " ^ m) 1

let write_pass_brief ~path ~content : (unit, cli_err) result =
  try
    Util.mkdir_p (Filename.dirname path);
    Util.write_file_atomic path content;
    Ok ()
  with
  | Sys_error m ->
      cli_error Names.e_io (`Assoc [ ("path", json_str path) ])
        ("Failed to write pass brief " ^ path ^ ": " ^ m) 1
  | Unix.Unix_error (e, fn, _) ->
      cli_error Names.e_io (`Assoc [ ("path", json_str path) ])
        (Printf.sprintf "Failed to write pass brief %s (%s: %s)" path fn (Unix.error_message e)) 1

(* ---------- target Book & config loading ---------- *)

let red_ink_copy_of rel_path =
  if Filename.check_suffix rel_path ".json" then
    Filename.chop_suffix rel_path ".json" ^ ".red-ink.json"
  else rel_path ^ ".red-ink.json"

let resolve_target_book ~root (target : Pass.target_ref) : (string * string, cli_err) result =
  let base_rel =
    match target with
    | Pass.Target_quest q -> Store.quest_json_path q
    | Pass.Target_map m ->
        Layout.maps_dir ^ "/" ^ m ^ "/" ^ Layout.map_file in
  let copy_rel = red_ink_copy_of base_rel in
  let copy_abs = Filename.concat root copy_rel in
  let base_abs = Filename.concat root base_rel in
  let chosen_opt =
    if Sys.file_exists copy_abs && not (Sys.is_directory copy_abs) then
      Some (copy_rel, copy_abs)
    else if Sys.file_exists base_abs && not (Sys.is_directory base_abs) then
      Some (base_rel, base_abs)
    else None in
  match chosen_opt with
  | None ->
      let kind, slug =
        match target with
        | Pass.Target_quest q -> ("quest book", q)
        | Pass.Target_map m -> ("map book", m) in
      cli_not_found kind slug
  | Some (rel, abs) ->
      let+ raw = read_file_r abs in
      (rel, raw)

let load_backpack_r ~root : (Backpack.t option, cli_err) result =
  match Backpack.load_opt root with
  | Ok opt -> Ok opt
  | Error detail ->
      cli_error Names.e_invalid_config
        (`Assoc [ ("file", json_str Layout.manifest_file); ("detail", json_str detail) ])
        ("Invalid " ^ Layout.manifest_file ^ ": " ^ detail) 1

let load_context_r ~root ~expected_repo : (Context_spec.t option, cli_err) result =
  match Context_spec.load_opt ?expected_repo root with
  | Ok opt -> Ok opt
  | Error errs ->
      cli_error Names.e_invalid_concepts
        (`Assoc [ ("file", json_str Layout.repo_context_file);
                  ("errors", `List (List.map json_str errs)) ])
        ("Invalid " ^ Layout.repo_context_file ^ ": " ^ String.concat "; " errs) 1

let resolve_lifecycle_opt ~root ~backpack_opt ~target ~target_raw =
  let repo_lc = Option.map (fun (c : Backpack.t) -> c.lifecycle) backpack_opt in
  match target, target_raw with
  | Some (Pass.Target_quest q), Some raw ->
      let quest_lc =
        match Quest_spec.parse_string raw with
        | Ok spec -> spec.Quest_spec.lifecycle
        | Error _ -> None in
      let map_lcs = Brief.enclosing_maps_on_disk ~root ~quest:q in
      (match Quest_spec.resolve_lifecycle ~quest_lc ~map_lcs ~repo_lc with
       | Ok resolved -> resolved
       | Error (`Ambiguous _) -> Option.map (fun lc -> (lc, Quest_spec.Repo_src)) repo_lc)
  | Some (Pass.Target_map _), Some raw ->
      let map_lc =
        try
          match Json_decode.assoc_opt "lifecycle" (Yojson.Safe.from_string raw) with
          | Some (`String s) -> Backpack.lifecycle_of_string s
          | _ -> None
        with Yojson.Json_error _ -> None in
      (match map_lc, repo_lc with
       | Some lc, _ -> Some (lc, Quest_spec.Map_src)
       | None, Some lc -> Some (lc, Quest_spec.Repo_src)
       | None, None -> None)
  | _ -> Option.map (fun lc -> (lc, Quest_spec.Repo_src)) repo_lc

let load_custom_prompts ~root (specs : Backpack.pass_spec list) ~should_skip
  : ((string * string) list, cli_err) result =
  let rec go acc = function
    | [] -> Ok (List.rev acc)
    | (sp : Backpack.pass_spec) :: rest ->
        if should_skip sp.ps_id <> None then go acc rest
        else
          match sp.ps_prompt_file with
          | None -> go acc rest
          | Some rel ->
              let abs = Filename.concat root rel in
              if not (Sys.file_exists abs) || Sys.is_directory abs then
                cli_not_found "prompt_file" rel
              else
                let* content = read_file_r abs in
                go ((sp.ps_id, content) :: acc) rest in
  go [] specs

(* ---------- CLI flag parsing ---------- *)

let parse_list_flags args : (string, cli_err) result =
  let rec go fmt seen = function
    | [] -> Ok fmt
    | "--format" :: v :: rest ->
        if seen then cli_usage "duplicate flag --format"
        else if v <> "json" && v <> "table" then
          cli_usage "--format must be json or table"
        else go v true rest
    | [ "--format" ] -> cli_usage "--format requires json or table"
    | a :: _ -> cli_usage ("unknown argument for pass list: " ^ a) in
  go "json" false args

type render_req = {
  rr_skill : Pass.skill_kind;
  rr_stage : Pass.stage;
  rr_target : Pass.target_ref option;
  rr_intent : string option;
  rr_force : bool;
}

let parse_render_args args : (render_req, cli_err) result =
  match args with
  | [] -> cli_usage "bp3 pass render requires <quest|map|red-ink> and --stage <entry|exit>"
  | skill_raw :: tail ->
      let* rr_skill =
        match Pass.skill_kind_of_string skill_raw with
        | Some sk -> Ok sk
        | None ->
            cli_usage
              (Printf.sprintf "unknown skill %S (expected %s)"
                 skill_raw (String.concat "|" Pass.valid_skills)) in
      let rec go stage quest map intent force = function
        | [] -> Ok (stage, quest, map, intent, force)
        | "--stage" :: v :: rest ->
            if stage <> None then cli_usage "duplicate flag --stage"
            else
              (match Pass.stage_of_string v with
               | Some st -> go (Some st) quest map intent force rest
               | None ->
                   cli_usage
                     (Printf.sprintf "invalid --stage %S (expected %s)"
                        v (String.concat "|" Pass.valid_stages)))
        | [ "--stage" ] -> cli_usage "--stage requires entry or exit"
        | "--quest" :: v :: rest ->
            if quest <> None then cli_usage "duplicate flag --quest"
            else if not (Store.valid_slug v) then cli_usage ("invalid --quest slug: " ^ v)
            else go stage (Some v) map intent force rest
        | [ "--quest" ] -> cli_usage "--quest requires a quest slug"
        | "--map" :: v :: rest ->
            if map <> None then cli_usage "duplicate flag --map"
            else if not (Store.valid_slug v) then cli_usage ("invalid --map slug: " ^ v)
            else go stage quest (Some v) intent force rest
        | [ "--map" ] -> cli_usage "--map requires a map slug"
        | "--intent" :: v :: rest ->
            if intent <> None then cli_usage "duplicate flag --intent"
            else if String.trim v = "" then cli_usage "--intent must be non-empty"
            else go stage quest map (Some (String.trim v)) force rest
        | [ "--intent" ] -> cli_usage "--intent requires a non-empty value"
        | "--force" :: rest ->
            if force then cli_usage "duplicate flag --force"
            else go stage quest map intent true rest
        | a :: _ -> cli_usage ("unknown argument for pass render: " ^ a) in
      let* (stage_opt, quest_opt, map_opt, rr_intent, rr_force) =
        go None None None None false tail in
      let* rr_stage =
        match stage_opt with
        | Some st -> Ok st
        | None -> cli_usage "--stage <entry|exit> is required" in
      let* rr_target =
        match quest_opt, map_opt with
        | Some _, Some _ -> cli_usage "pass --quest or --map, not both"
        | Some q, None -> Ok (Some (Pass.Target_quest q))
        | None, Some m -> Ok (Some (Pass.Target_map m))
        | None, None -> Ok None in
      if rr_stage = Pass.Exit && rr_intent <> None then
        cli_usage "--intent is not allowed with --stage exit (pass --quest or --map)"
      else if (rr_stage = Pass.Exit || rr_skill = Pass.Red_ink) && rr_target = None then
        cli_usage "explicit --quest <q> or --map <m> is required for --stage exit and red-ink"
      else
        Ok { rr_skill; rr_stage; rr_target; rr_intent; rr_force }

(* ---------- subcommands ---------- *)

let do_list args : (int, cli_err) result =
  let* fmt = parse_list_flags args in
  let root = current_root () in
  let* bp_opt = load_backpack_r ~root in
  let pp =
    match bp_opt with
    | Some cfg -> cfg.Backpack.planning_passes
    | None -> Backpack.default_planning_passes in
  if fmt = "table" then print_string (Pass.render_list_table pp)
  else print_endline (Yojson.Safe.to_string (Pass.render_list_json pp));
  Ok 0

let do_render args : (int, cli_err) result =
  let* req = parse_render_args args in
  let root = current_root () in
  let* bp_opt = load_backpack_r ~root in
  let pp =
    match bp_opt with
    | Some cfg -> cfg.Backpack.planning_passes
    | None -> Backpack.default_planning_passes in
  let expected_repo = Option.map (fun (c : Backpack.t) -> c.repo) bp_opt in
  let* context = load_context_r ~root ~expected_repo in
  let* (target_path, target_raw) =
    match req.rr_target with
    | None -> Ok (None, None)
    | Some tr ->
        let+ (rel, raw) = resolve_target_book ~root tr in
        (Some rel, Some raw) in
  let lifecycle = resolve_lifecycle_opt ~root ~backpack_opt:bp_opt ~target:req.rr_target ~target_raw in
  let lifecycle_note = Option.bind bp_opt (fun (c : Backpack.t) -> c.lifecycle_note) in
  let base_inp : Pass.render_input = {
    skill = req.rr_skill;
    stage = req.rr_stage;
    target = req.rr_target;
    intent = req.rr_intent;
    lifecycle;
    lifecycle_note;
    context;
    target_path;
    target_raw;
    force = req.rr_force;
    custom_prompts = [];
  } in
  let stage_specs = Pass.specs_for_stage pp req.rr_stage in
  let* custom_prompts =
    load_custom_prompts ~root stage_specs ~should_skip:(Pass.should_skip base_inp) in
  let inp = { base_inp with custom_prompts } in
  let planned = Pass.plan_stage pp inp in
  let repo_dir = Worktree.repo_desks_dir () in
  let target_key = Pass.target_key_of ~target:req.rr_target ~intent:req.rr_intent in
  let skill_s = Pass.skill_kind_to_string req.rr_skill in
  let stage_s = Pass.stage_to_string req.rr_stage in
  let rec materialize acc = function
    | [] -> Ok (List.rev acc)
    | (p : Pass.planned_pass) :: rest ->
        let model_json =
          match p.pp_model with
          | Some m -> json_str (Backpack.model_tier_to_string m)
          | None -> `Null in
        if p.pp_skipped then
          let item = `Assoc [
            ("id", json_str p.pp_id);
            ("model", model_json);
            ("skipped", `Bool true);
            ("skip_reason", match p.pp_skip_reason with Some r -> json_str r | None -> `Null);
            ("brief_path", `Null);
            ("brief_digest", `Null);
            ("prompt_stub", `Null);
          ] in
          materialize (item :: acc) rest
        else
          let body = Option.value ~default:"" p.pp_brief in
          let brief_path = Layout.pass_brief_path repo_dir target_key skill_s stage_s p.pp_id in
          let* () = write_pass_brief ~path:brief_path ~content:body in
          let (digest, stub) = Pass.prompt_stub_of ~header:p.pp_header ~brief_path ~rendered:body in
          let item = `Assoc [
            ("id", json_str p.pp_id);
            ("model", model_json);
            ("skipped", `Bool false);
            ("skip_reason", `Null);
            ("brief_path", json_str brief_path);
            ("brief_digest", json_str digest);
            ("prompt_stub", json_str stub);
          ] in
          materialize (item :: acc) rest in
  let* passes_json = materialize [] planned in
  let target_json =
    match req.rr_target with
    | Some tr -> json_str (Pass.target_ref_to_string tr)
    | None -> `Null in
  let out = `Assoc [
    ("ok", `Bool true);
    ("skill", json_str skill_s);
    ("stage", json_str stage_s);
    ("target", target_json);
    ("passes", `List passes_json);
  ] in
  print_endline (Yojson.Safe.to_string out);
  Ok 0

let run argv =
  match argv with
  | [] | "-h" :: _ | "--help" :: _ ->
      print_string help_pass; 0
  | "list" :: rest ->
      if List.exists is_help rest then (print_string help_pass; 0)
      else unwrap_cli_result (do_list rest)
  | "render" :: rest ->
      if List.exists is_help rest then (print_string help_pass; 0)
      else unwrap_cli_result (do_render rest)
  | sub :: _ ->
      unwrap_cli_result (cli_usage ("unknown pass subcommand: " ^ sub ^ " (expected list|render)"))
