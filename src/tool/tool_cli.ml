(* tool_cli — standalone CLI door for `bp3 tool list|teach|install|check`.
   Works outside git repositories for `list` and explicit `<tool>...` arguments;
   resolves current repo `backpack.json#uses_tools` (or current `llm-tool`
   repo on `check`) when `<tool>...` is omitted. *)

open Gitx
open Syntax.Result_syntax

let help_tool =
  "bp3 tool - catalog, teach, install, and check llm-tool CLI plugins:\n\
  bp3 tool list [--format json|table|list]\n\
  bp3 tool teach [<tool>...] [--format md|json] [--offline]\n\
  bp3 tool install [<tool>...] [--harness=pi|claude|codex|muse|agy|all | --harness <h>]\n\
  bp3 tool check [<tool>...] [--format json|table]\n\
  bp3 tool -h | --help\n\n\
Notes:\n\
  - `list` and explicit `<tool>...` calls work anywhere (outside git repos too).\n\
  - Omitting `<tool>...` resolves `backpack.json#uses_tools` (or current `llm-tool` repo on `check`).\n\
  - `install` writes YAML-frontmattered SKILL.md files into global harness dirs with a\n\
    marker disjoint from `bp3 skills install`, refusing E_PROTECTED_FILE on unowned files.\n\n\
Exit codes:\n\
  0  ok (all checks passed)\n\
  1  conformance check failed, invalid config, protected file, or I/O error\n\
  2  usage error or tool not found (E_USAGE, E_NOT_FOUND)\n"

let is_help = function "-h" | "--help" -> true | _ -> false

let is_flag s = String.length s > 0 && s.[0] = '-'

let resolve_fmt_r ?default_tty ?default_pipe ~allowed ~stdout_is_tty fmt_opt =
  match Db.resolve_format ?default_tty ?default_pipe ~allowed ~stdout_is_tty fmt_opt with
  | Ok f -> Ok f
  | Error msg -> cli_usage msg

let parse_list_args ?(stdout_is_tty = Db.stdout_is_tty ()) args : (string, cli_err) result =
  let allowed = [ "json"; "table"; "list" ] in
  let rec go fmt_opt args =
    match Db.split_opt_value "--format" args with
    | Some (Error m) -> cli_usage m
    | Some (Ok (v, rest)) ->
        if fmt_opt <> None then cli_usage "duplicate flag --format"
        else go (Some v) rest
    | None ->
        (match args with
         | [] -> resolve_fmt_r ~allowed ~stdout_is_tty fmt_opt
         | a :: _ -> cli_usage ("unknown argument for tool list: " ^ a)) in
  go None args

let parse_teach_args ?(stdout_is_tty = Db.stdout_is_tty ()) args : (string list * string * bool, cli_err) result =
  let allowed = [ "md"; "json" ] in
  let rec go names fmt_opt offline args =
    match Db.split_opt_value "--format" args with
    | Some (Error m) -> cli_usage m
    | Some (Ok (v, rest)) ->
        if fmt_opt <> None then cli_usage "duplicate flag --format"
        else go names (Some v) offline rest
    | None ->
        (match args with
         | [] ->
             let+ fmt = resolve_fmt_r ~default_tty:"md" ~default_pipe:"md" ~allowed ~stdout_is_tty fmt_opt in
             (List.rev names, fmt, offline)
         | "--offline" :: rest ->
             if offline then cli_usage "duplicate flag --offline"
             else go names fmt_opt true rest
         | f :: _ when is_flag f -> cli_usage ("unknown flag for tool teach: " ^ f)
         | pos :: rest ->
             if not (Store.valid_slug pos) then cli_usage ("invalid tool name: " ^ pos)
             else go (pos :: names) fmt_opt offline rest) in
  go [] None false args

let resolve_harnesses h_opt =
  let raw = Option.value h_opt ~default:"all" in
  if raw = "all" then Ok Skills.all_harnesses
  else
    match Skills.global_harness_target raw with
    | Some _ -> Ok [ raw ]
    | None ->
        cli_usage
          (Printf.sprintf "unknown --harness %S (expected %s|all)"
             raw (String.concat "|" Skills.all_harnesses))

let parse_install_args args : (string list * string list, cli_err) result =
  let rec go names h_opt args =
    match Db.split_opt_value "--harness" args with
    | Some (Error m) -> cli_usage m
    | Some (Ok (v, rest)) ->
        if h_opt <> None then cli_usage "duplicate flag --harness"
        else go names (Some v) rest
    | None ->
        (match args with
         | [] ->
             let+ hs = resolve_harnesses h_opt in
             (List.rev names, hs)
         | f :: _ when is_flag f -> cli_usage ("unknown flag for tool install: " ^ f)
         | pos :: rest ->
             if not (Store.valid_slug pos) then cli_usage ("invalid tool name: " ^ pos)
             else go (pos :: names) h_opt rest) in
  go [] None args

let parse_check_args ?(stdout_is_tty = Db.stdout_is_tty ()) args : (string list * string, cli_err) result =
  let allowed = [ "json"; "table" ] in
  let rec go names fmt_opt args =
    match Db.split_opt_value "--format" args with
    | Some (Error m) -> cli_usage m
    | Some (Ok (v, rest)) ->
        if fmt_opt <> None then cli_usage "duplicate flag --format"
        else go names (Some v) rest
    | None ->
        (match args with
         | [] ->
             let+ fmt = resolve_fmt_r ~allowed ~stdout_is_tty fmt_opt in
             (List.rev names, fmt)
         | f :: _ when is_flag f -> cli_usage ("unknown flag for tool check: " ^ f)
         | pos :: rest ->
             if not (Store.valid_slug pos) then cli_usage ("invalid tool name: " ^ pos)
             else go (pos :: names) fmt_opt rest) in
  go [] None args

let do_list args : (int, cli_err) result =
  let* fmt = parse_list_args args in
  let+ entries = Tool_io.load_catalog () in
  (match fmt with
   | "table" -> print_string (Tool.format_list_table entries)
   | "list" ->
       print_string (Db.format_list (List.map (fun (e : Tool.catalog_entry) -> e.ce_name) entries))
   | _ -> print_endline (Yojson.Safe.to_string (Tool.list_to_json entries)));
  0

let do_teach args : (int, cli_err) result =
  let* (names, fmt, offline) = parse_teach_args args in
  let+ tools = Tool_io.resolve_targets ~mode:`Teach names in
  let results = Tool_io.run_teach ~offline tools in
  if fmt = "json" then
    print_endline (Yojson.Safe.to_string (Tool.teach_to_json results))
  else begin
    let cards = List.map (fun (r : Tool.teach_result) -> String.trim r.tr_card) results in
    print_endline (String.concat "\n\n---\n\n" cards)
  end;
  0

let do_install args : (int, cli_err) result =
  let* (names, harnesses) = parse_install_args args in
  let* tools = Tool_io.resolve_targets ~mode:`Install names in
  let+ (installed, skipped) = Tool_io.run_install ~harnesses tools in
  let out = `Assoc [
    ("ok", `Bool true);
    ("installed", `List (List.map json_str installed));
    ("skipped", `List (List.map json_str skipped));
  ] in
  print_endline (Yojson.Safe.to_string out);
  0

let do_check args : (int, cli_err) result =
  let* (names, fmt) = parse_check_args args in
  let+ tools = Tool_io.resolve_targets ~mode:`Check names in
  let reports = Tool_io.run_check tools in
  let all_ok = List.for_all (fun (r : Tool.check_report) -> r.cr_ok) reports in
  if fmt = "table" then print_string (Tool.format_check_table reports)
  else print_endline (Yojson.Safe.to_string (Tool.check_to_json reports));
  if all_ok then 0 else 1

let run argv =
  match argv with
  | [] | "-h" :: _ | "--help" :: _ ->
      print_string help_tool; 0
  | "list" :: rest ->
      if List.exists is_help rest then (print_string help_tool; 0)
      else unwrap_cli_result (do_list rest)
  | "teach" :: rest ->
      if List.exists is_help rest then (print_string help_tool; 0)
      else unwrap_cli_result (do_teach rest)
  | "install" :: rest ->
      if List.exists is_help rest then (print_string help_tool; 0)
      else unwrap_cli_result (do_install rest)
  | "check" :: rest ->
      if List.exists is_help rest then (print_string help_tool; 0)
      else unwrap_cli_result (do_check rest)
  | sub :: _ ->
      unwrap_cli_result
        (cli_usage ("unknown tool subcommand: " ^ sub ^ " (expected list|teach|install|check)"))
