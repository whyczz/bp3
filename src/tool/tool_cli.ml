(* tool_cli — standalone CLI door for `bp3 tool list|teach|install|check`.
   Works outside git repositories for `list` and explicit `<tool>...` arguments;
   resolves current repo `backpack.json#uses_tools` (or current `domain="llm-tool"`
   repo on `check`) when `<tool>...` is omitted. *)

open Gitx
open Syntax.Result_syntax

let help_tool =
  "bp3 tool - catalog, teach, install, and check domain=\"llm-tool\" CLI plugins:\n\
  bp3 tool list [--format json|table]\n\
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

let accept_format ~allowed ~seen v =
  if seen then cli_usage "duplicate flag --format"
  else if List.mem v allowed then Ok v
  else cli_usage ("--format must be " ^ String.concat " or " allowed)

let split_format_arg = function
  | "--format" :: v :: rest -> Some (Ok (v, rest))
  | [ "--format" ] -> Some (Error "missing")
  | a :: rest when String.starts_with ~prefix:"--format=" a ->
      let v = String.sub a 9 (String.length a - 9) in
      Some (Ok (v, rest))
  | _ -> None

let parse_list_args args : (string, cli_err) result =
  let allowed = [ "json"; "table" ] in
  let rec go fmt seen args =
    match split_format_arg args with
    | Some (Error _) -> cli_usage "--format requires json or table"
    | Some (Ok (v, rest)) ->
        let* fmt' = accept_format ~allowed ~seen v in
        go fmt' true rest
    | None ->
        (match args with
         | [] -> Ok fmt
         | a :: _ -> cli_usage ("unknown argument for tool list: " ^ a)) in
  go "json" false args

let parse_teach_args args : (string list * string * bool, cli_err) result =
  let allowed = [ "md"; "json" ] in
  let rec go names fmt fmt_set offline args =
    match split_format_arg args with
    | Some (Error _) -> cli_usage "--format requires md or json"
    | Some (Ok (v, rest)) ->
        let* fmt' = accept_format ~allowed ~seen:fmt_set v in
        go names fmt' true offline rest
    | None ->
        (match args with
         | [] -> Ok (List.rev names, fmt, offline)
         | "--offline" :: rest ->
             if offline then cli_usage "duplicate flag --offline"
             else go names fmt fmt_set true rest
         | f :: _ when is_flag f -> cli_usage ("unknown flag for tool teach: " ^ f)
         | pos :: rest ->
             if not (Store.valid_slug pos) then cli_usage ("invalid tool name: " ^ pos)
             else go (pos :: names) fmt fmt_set offline rest) in
  go [] "md" false false args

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
  let rec go names h_opt = function
    | [] ->
        let+ hs = resolve_harnesses h_opt in
        (List.rev names, hs)
    | "--harness" :: v :: rest ->
        if h_opt <> None then cli_usage "duplicate flag --harness"
        else go names (Some v) rest
    | [ "--harness" ] -> cli_usage "--harness requires a value"
    | a :: rest when String.starts_with ~prefix:"--harness=" a ->
        if h_opt <> None then cli_usage "duplicate flag --harness"
        else
          let v = String.sub a 10 (String.length a - 10) in
          go names (Some v) rest
    | f :: _ when is_flag f -> cli_usage ("unknown flag for tool install: " ^ f)
    | pos :: rest ->
        if not (Store.valid_slug pos) then cli_usage ("invalid tool name: " ^ pos)
        else go (pos :: names) h_opt rest in
  go [] None args

let parse_check_args args : (string list * string, cli_err) result =
  let allowed = [ "json"; "table" ] in
  let rec go names fmt fmt_set args =
    match split_format_arg args with
    | Some (Error _) -> cli_usage "--format requires json or table"
    | Some (Ok (v, rest)) ->
        let* fmt' = accept_format ~allowed ~seen:fmt_set v in
        go names fmt' true rest
    | None ->
        (match args with
         | [] -> Ok (List.rev names, fmt)
         | f :: _ when is_flag f -> cli_usage ("unknown flag for tool check: " ^ f)
         | pos :: rest ->
             if not (Store.valid_slug pos) then cli_usage ("invalid tool name: " ^ pos)
             else go (pos :: names) fmt fmt_set rest) in
  go [] "json" false args

let do_list args : (int, cli_err) result =
  let* fmt = parse_list_args args in
  let+ entries = Tool_io.load_catalog () in
  if fmt = "table" then print_string (Tool.format_list_table entries)
  else print_endline (Yojson.Safe.to_string (Tool.list_to_json entries));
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
