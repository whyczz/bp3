(* log_cli — standalone read-only CLI door for `bp3 log`.
   Works outside git repositories; never creates BP3_DB; renders JSON
   verdicts via Gitx.unwrap_cli_result on all refusals. *)

open Gitx
open Syntax.Result_syntax

let help_log =
  "bp3 log - read-only cross-repo activity feed (bp3.sqlite v5 + registered repo git history):\n\
  \  bp3 log [--last <N>d|<N>h | --from <YYYY-MM-DD|RFC3339> [--to <YYYY-MM-DD|RFC3339>]]\n\
  \          [--repo <name>]... [--kind <k>]... [--milestones]\n\
  \          [--branches all|default] [--mine] [--author <email|name>]...\n\
  \          [--limit <N>] [--format json|table]\n\
  \  bp3 log -h | --help\n\n\
  Kinds (--kind repeatable, no CSV):\n\
  \  release | commit | quest | red_ink | map | deploy | ticket\n\n\
  Env:\n\
  \  BP3_DB                 SQLite control-plane path (never created when absent)\n\
  \  BP3_LOG_GIT_TIMEOUT_S  Per-git timeout in seconds (1.0..60.0, default 5.0)\n\n\
  Exit codes:\n\
  \  0  clean read (including empty results or non-fatal per-repo warnings[])\n\
  \  1  transient SQLite busy (E_DB_BUSY) or corrupt/<v5 DB error (E_DB_ERROR)\n\
  \  2  usage error or unknown --repo (E_USAGE, E_NOT_FOUND)\n"

let is_help = function "-h" | "--help" -> true | _ -> false

let split_opt_value flag args =
  let prefix = flag ^ "=" in
  match args with
  | f :: v :: rest when f = flag -> Some (Ok (v, rest))
  | [ f ] when f = flag -> Some (Error (flag ^ " requires a value"))
  | a :: rest when String.starts_with ~prefix a ->
      let plen = String.length prefix in
      let v = String.sub a plen (String.length a - plen) in
      Some (Ok (v, rest))
  | _ -> None

let parse_timeout_env () : (float, cli_err) result =
  match Sys.getenv_opt "BP3_LOG_GIT_TIMEOUT_S" with
  | None -> Ok Log_io.default_git_timeout_s
  | Some raw ->
      let s = String.trim raw in
      if s = "" then Ok Log_io.default_git_timeout_s
      else
        match float_of_string_opt s with
        | Some v when Float.is_finite v && v >= 1.0 && v <= 60.0 -> Ok v
        | _ ->
            cli_usage
              (Printf.sprintf
                 "invalid BP3_LOG_GIT_TIMEOUT_S=%S (expected float in 1.0..60.0)" raw)

type raw_flags = {
  rf_last : string option;
  rf_from : string option;
  rf_to : string option;
  rf_repos : string list;
  rf_kinds : Log.event_kind list;
  rf_milestones : bool;
  rf_branches : Log.branch_scope option;
  rf_mine : bool;
  rf_authors : string list;
  rf_limit : int option;
  rf_fmt : string option;
}

let empty_raw =
  {
    rf_last = None;
    rf_from = None;
    rf_to = None;
    rf_repos = [];
    rf_kinds = [];
    rf_milestones = false;
    rf_branches = None;
    rf_mine = false;
    rf_authors = [];
    rf_limit = None;
    rf_fmt = None;
  }

let parse_args ~now_s args : (Log.query, cli_err) result =
  let rec go acc args =
    match split_opt_value "--last" args with
    | Some (Error m) -> cli_usage m
    | Some (Ok (v, rest)) ->
        if acc.rf_last <> None then cli_usage "duplicate flag --last"
        else go { acc with rf_last = Some v } rest
    | None -> (
        match split_opt_value "--from" args with
        | Some (Error m) -> cli_usage m
        | Some (Ok (v, rest)) ->
            if acc.rf_from <> None then cli_usage "duplicate flag --from"
            else go { acc with rf_from = Some v } rest
        | None -> (
            match split_opt_value "--to" args with
            | Some (Error m) -> cli_usage m
            | Some (Ok (v, rest)) ->
                if acc.rf_to <> None then cli_usage "duplicate flag --to"
                else go { acc with rf_to = Some v } rest
            | None -> (
                match split_opt_value "--repo" args with
                | Some (Error m) -> cli_usage m
                | Some (Ok (v, rest)) ->
                    let s = String.trim v in
                    if s = "" then cli_usage "--repo must be non-empty"
                    else go { acc with rf_repos = acc.rf_repos @ [ s ] } rest
                | None -> (
                    match split_opt_value "--kind" args with
                    | Some (Error m) -> cli_usage m
                    | Some (Ok (v, rest)) -> (
                        match Log.kind_of_string (String.trim v) with
                        | Some k -> go { acc with rf_kinds = acc.rf_kinds @ [ k ] } rest
                        | None ->
                            cli_usage
                              (Printf.sprintf
                                 "invalid --kind %S (expected one of: release|commit|quest|red_ink|map|deploy|ticket; repeatable, no CSV)"
                                 v))
                    | None -> (
                        match split_opt_value "--branches" args with
                        | Some (Error m) -> cli_usage m
                        | Some (Ok (v, rest)) ->
                            if acc.rf_branches <> None then cli_usage "duplicate flag --branches"
                            else (
                              match Log.branch_scope_of_string (String.trim v) with
                              | Some b -> go { acc with rf_branches = Some b } rest
                              | None ->
                                  cli_usage
                                    (Printf.sprintf "invalid --branches %S (expected all or default)" v))
                        | None -> (
                            match split_opt_value "--author" args with
                            | Some (Error m) -> cli_usage m
                            | Some (Ok (v, rest)) ->
                                let s = String.trim v in
                                if s = "" then cli_usage "--author must be non-empty"
                                else go { acc with rf_authors = acc.rf_authors @ [ s ] } rest
                            | None -> (
                                match split_opt_value "--limit" args with
                                | Some (Error m) -> cli_usage m
                                | Some (Ok (v, rest)) ->
                                    if acc.rf_limit <> None then cli_usage "duplicate flag --limit"
                                    else (
                                      match int_of_string_opt (String.trim v) with
                                      | Some n when n > 0 ->
                                          go { acc with rf_limit = Some n } rest
                                      | _ ->
                                          cli_usage
                                            (Printf.sprintf
                                               "invalid --limit %S (expected positive integer)" v))
                                | None -> (
                                    match split_opt_value "--format" args with
                                    | Some (Error m) -> cli_usage m
                                    | Some (Ok (v, rest)) ->
                                        if acc.rf_fmt <> None then
                                          cli_usage "duplicate flag --format"
                                        else
                                          let fmt = String.trim v in
                                          if fmt = "json" || fmt = "table" then
                                            go { acc with rf_fmt = Some fmt } rest
                                          else cli_usage "--format must be json or table"
                                    | None -> (
                                        match args with
                                        | [] -> Ok acc
                                        | "--milestones" :: rest ->
                                            if acc.rf_milestones then
                                              cli_usage "duplicate flag --milestones"
                                            else go { acc with rf_milestones = true } rest
                                        | "--mine" :: rest ->
                                            if acc.rf_mine then cli_usage "duplicate flag --mine"
                                            else go { acc with rf_mine = true } rest
                                        | a :: _ ->
                                            cli_usage ("unknown argument for bp3 log: " ^ a)))))))))) in
  let* rf = go empty_raw args in
  if rf.rf_milestones && rf.rf_kinds <> [] then
    cli_usage "--milestones cannot be combined with --kind"
  else
    let* window =
      match
        Log.resolve_window ~now_s ~last:rf.rf_last ~from_raw:rf.rf_from ~to_raw:rf.rf_to
      with
      | Ok w -> Ok w
      | Error msg -> cli_usage msg in
    Ok
      {
        Log.window;
        repos = rf.rf_repos;
        kinds = rf.rf_kinds;
        milestones = rf.rf_milestones;
        branches = Option.value rf.rf_branches ~default:Log.All_local;
        mine = rf.rf_mine;
        authors = rf.rf_authors;
        limit = rf.rf_limit;
        fmt = Option.value rf.rf_fmt ~default:"json";
      }

let do_log args : (int, cli_err) result =
  let* timeout_s = parse_timeout_env () in
  let now_s = int_of_float (Clock.time ()) in
  let* q = parse_args ~now_s args in
  let+ rep = Log_io.run ~timeout_s q in
  if q.fmt = "table" then print_string (Log.to_table rep)
  else print_endline (Yojson.Safe.to_string (Log.to_json rep));
  0

let run argv =
  if List.exists is_help argv then (print_string help_log; 0)
  else unwrap_cli_result (do_log argv)
