(* registry_cli — standalone CLI door for `bp3 registry list|find|status|up|rollback|history`.
   Works outside git repositories; strictly read-only (never creates BP3_DB)
   on list, find, status, and history. *)

open Gitx
open Syntax.Result_syntax

let help_registry =
  "bp3 registry - unified host registry & deployment plane (2A tools + 2B services):\n\
  bp3 registry list [--type tool|service] [--format json|table|list]\n\
  bp3 registry find [<query>] [--provides <cap|prefix*>] [--type tool|service] [--format json|table|list]\n\
  bp3 registry status [<name>...] [--type tool|service] [--probe] [--format json|table]\n\
  bp3 registry up (<name>... | --all) [--type tool|service] [--target <t>] [--ref <v>] [--build] [--force] [--harness=...] [--no-check] [--dry-run] [--format json|table]\n\
  bp3 registry rollback <name> --target <t> [--to <ref>] [--dry-run] [--format json|table]\n\
  bp3 registry history [<name>] [--target <t>] [--last N] [--format json|table]\n\
  bp3 registry -h | --help\n\n\
Notes:\n\
  - Works anywhere (outside git repos too); `list|find|status|history` never create BP3_DB.\n\
  - `up` resolves canonical repo roots from `bp3 repo` (never ephemeral /tmp/bp3-desks/).\n\
  - `status --probe` runs bounded 5s live health checks (`<bin> health` / `verify_cmd`).\n\n\
Exit codes:\n\
  0  ok (clean read, converged up, or clean rollback)\n\
  1  drift, unhealthy probe, protected file, lifecycle gate, promote_from unmet, build/deploy/check failure\n\
  2  usage error or unknown repo/target/ref/binary (E_USAGE, E_NOT_FOUND)\n"

let is_help = function "-h" | "--help" -> true | _ -> false
let is_flag s = String.length s > 0 && s.[0] = '-'

let resolve_fmt_r ?default_tty ?default_pipe ~allowed ~stdout_is_tty fmt_opt =
  match Db.resolve_format ?default_tty ?default_pipe ~allowed ~stdout_is_tty fmt_opt with
  | Ok f -> Ok f
  | Error msg -> cli_usage msg

let accept_type ~seen v =
  if seen <> None then cli_usage "duplicate flag --type"
  else
    match Registry.entry_type_of_string v with
    | Some t -> Ok t
    | None ->
        cli_usage
          (Printf.sprintf "invalid --type %S (expected %s)"
             v (String.concat "|" Registry.valid_entry_types))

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

(* ---------- Pure argv parsers ---------- *)

let parse_list_args ?(stdout_is_tty = Db.stdout_is_tty ()) args : (Registry.entry_type option * string, cli_err) result =
  let rec go ty fmt_opt args =
    match Db.split_opt_value "--type" args with
    | Some (Error m) -> cli_usage m
    | Some (Ok (v, rest)) ->
        let* t = accept_type ~seen:ty v in
        go (Some t) fmt_opt rest
    | None ->
        (match Db.split_opt_value "--format" args with
         | Some (Error m) -> cli_usage m
         | Some (Ok (v, rest)) ->
             if fmt_opt <> None then cli_usage "duplicate flag --format"
             else go ty (Some v) rest
         | None ->
             (match args with
              | [] ->
                  let+ fmt = resolve_fmt_r ~allowed:[ "json"; "table"; "list" ] ~stdout_is_tty fmt_opt in
                  (ty, fmt)
              | a :: _ -> cli_usage ("unknown argument for registry list: " ^ a))) in
  go None None args

type find_args = {
  fa_query : string option;
  fa_provides : string option;
  fa_type : Registry.entry_type option;
  fa_format : string;
}

let parse_find_args ?(stdout_is_tty = Db.stdout_is_tty ()) args : (find_args, cli_err) result =
  let rec go query provides ty fmt_opt args =
    match Db.split_opt_value "--provides" args with
    | Some (Error m) -> cli_usage m
    | Some (Ok (v, rest)) ->
        if provides <> None then cli_usage "duplicate flag --provides"
        else if String.trim v = "" then cli_usage "--provides must be non-empty"
        else go query (Some (String.trim v)) ty fmt_opt rest
    | None ->
        (match Db.split_opt_value "--type" args with
         | Some (Error m) -> cli_usage m
         | Some (Ok (v, rest)) ->
             let* t = accept_type ~seen:ty v in
             go query provides (Some t) fmt_opt rest
         | None ->
             (match Db.split_opt_value "--format" args with
              | Some (Error m) -> cli_usage m
              | Some (Ok (v, rest)) ->
                  if fmt_opt <> None then cli_usage "duplicate flag --format"
                  else go query provides ty (Some v) rest
              | None ->
                  (match args with
                   | [] ->
                       let* fmt =
                         resolve_fmt_r ~allowed:[ "json"; "table"; "list" ] ~stdout_is_tty fmt_opt in
                       if query = None && provides = None then
                         cli_usage "registry find requires <query> or --provides <cap|prefix*>"
                       else
                         Ok { fa_query = query; fa_provides = provides; fa_type = ty; fa_format = fmt }
                   | f :: _ when is_flag f -> cli_usage ("unknown flag for registry find: " ^ f)
                   | pos :: rest ->
                       if query <> None then cli_usage ("unexpected extra positional for registry find: " ^ pos)
                       else if String.trim pos = "" then cli_usage "query must be non-empty"
                       else go (Some (String.trim pos)) provides ty fmt_opt rest))) in
  go None None None None args

type status_args = {
  sa_names : string list;
  sa_type : Registry.entry_type option;
  sa_probe : bool;
  sa_format : string;
}

let parse_status_args ?(stdout_is_tty = Db.stdout_is_tty ()) args : (status_args, cli_err) result =
  let rec go names ty probe fmt_opt args =
    match Db.split_opt_value "--type" args with
    | Some (Error m) -> cli_usage m
    | Some (Ok (v, rest)) ->
        let* t = accept_type ~seen:ty v in
        go names (Some t) probe fmt_opt rest
    | None ->
        (match Db.split_opt_value "--format" args with
         | Some (Error m) -> cli_usage m
         | Some (Ok (v, rest)) ->
             if fmt_opt <> None then cli_usage "duplicate flag --format"
             else go names ty probe (Some v) rest
         | None ->
             (match args with
              | [] ->
                  let+ fmt = resolve_fmt_r ~allowed:[ "json"; "table" ] ~stdout_is_tty fmt_opt in
                  { sa_names = List.rev names; sa_type = ty; sa_probe = probe; sa_format = fmt }
              | "--probe" :: rest ->
                  if probe then cli_usage "duplicate flag --probe"
                  else go names ty true fmt_opt rest
              | f :: _ when is_flag f -> cli_usage ("unknown flag for registry status: " ^ f)
              | pos :: rest ->
                  if not (Store.valid_slug pos) then cli_usage ("invalid repo name: " ^ pos)
                  else go (pos :: names) ty probe fmt_opt rest)) in
  go [] None false None args

type up_acc = {
  ua_names : string list;
  ua_all : bool;
  ua_type : Registry.entry_type option;
  ua_target : string option;
  ua_ref : string option;
  ua_build : bool;
  ua_force : bool;
  ua_harness : string option;
  ua_no_check : bool;
  ua_dry_run : bool;
  ua_fmt_opt : string option;
}

let parse_up_args args : (Registry_io.up_opts * string, cli_err) result =
  let init = {
    ua_names = []; ua_all = false; ua_type = None; ua_target = None;
    ua_ref = None; ua_build = false; ua_force = false; ua_harness = None;
    ua_no_check = false; ua_dry_run = false; ua_fmt_opt = None;
  } in
  let opt_step acc args =
    match Db.split_opt_value "--type" args with
    | Some (Error m) -> Some (cli_usage m)
    | Some (Ok (v, rest)) ->
        Some (let+ t = accept_type ~seen:acc.ua_type v in ({ acc with ua_type = Some t }, rest))
    | None ->
    match Db.split_opt_value "--target" args with
    | Some (Error m) -> Some (cli_usage m)
    | Some (Ok (v, rest)) ->
        Some (
          if acc.ua_target <> None then cli_usage "duplicate flag --target"
          else if String.trim v = "" then cli_usage "--target must be non-empty"
          else Ok ({ acc with ua_target = Some (String.trim v) }, rest))
    | None ->
    match Db.split_opt_value "--ref" args with
    | Some (Error m) -> Some (cli_usage m)
    | Some (Ok (v, rest)) ->
        Some (
          if acc.ua_ref <> None then cli_usage "duplicate flag --ref"
          else if String.trim v = "" then cli_usage "--ref must be non-empty"
          else Ok ({ acc with ua_ref = Some (String.trim v) }, rest))
    | None ->
    match Db.split_opt_value "--harness" args with
    | Some (Error m) -> Some (cli_usage m)
    | Some (Ok (v, rest)) ->
        Some (
          if acc.ua_harness <> None then cli_usage "duplicate flag --harness"
          else Ok ({ acc with ua_harness = Some v }, rest))
    | None ->
    match Db.split_opt_value "--format" args with
    | Some (Error m) -> Some (cli_usage m)
    | Some (Ok (v, rest)) ->
        Some (
          if acc.ua_fmt_opt <> None then cli_usage "duplicate flag --format"
          else Ok ({ acc with ua_fmt_opt = Some v }, rest))
    | None -> None in
  let rec go acc args =
    match opt_step acc args with
    | Some res ->
        let* (acc', rest) = res in
        go acc' rest
    | None ->
        (match args with
         | [] ->
             let* fmt =
               resolve_fmt_r ~default_tty:"json" ~default_pipe:"json"
                 ~allowed:[ "json"; "table" ] ~stdout_is_tty:false acc.ua_fmt_opt in
             let* harnesses = resolve_harnesses acc.ua_harness in
             let rev_names = List.rev acc.ua_names in
             if acc.ua_all && rev_names <> [] then
               cli_usage "cannot combine --all with explicit <name>..."
             else if (not acc.ua_all) && rev_names = [] then
               cli_usage "registry up requires <name>... or --all"
             else
               Ok ({
                 Registry_io.uo_names = rev_names;
                 uo_all = acc.ua_all;
                 uo_entry_type = acc.ua_type;
                 uo_target = acc.ua_target;
                 uo_ref = acc.ua_ref;
                 uo_build = acc.ua_build;
                 uo_force = acc.ua_force;
                 uo_harnesses = harnesses;
                 uo_no_check = acc.ua_no_check;
                 uo_dry_run = acc.ua_dry_run;
                 uo_triggered_by = "registry_up";
                 uo_decider = Registry_io.current_decider ();
               }, fmt)
         | "--all" :: rest ->
             if acc.ua_all then cli_usage "duplicate flag --all"
             else go { acc with ua_all = true } rest
         | "--build" :: rest ->
             if acc.ua_build then cli_usage "duplicate flag --build"
             else go { acc with ua_build = true } rest
         | "--force" :: rest ->
             if acc.ua_force then cli_usage "duplicate flag --force"
             else go { acc with ua_force = true } rest
         | "--no-check" :: rest ->
             if acc.ua_no_check then cli_usage "duplicate flag --no-check"
             else go { acc with ua_no_check = true } rest
         | "--dry-run" :: rest ->
             if acc.ua_dry_run then cli_usage "duplicate flag --dry-run"
             else go { acc with ua_dry_run = true } rest
         | f :: _ when is_flag f -> cli_usage ("unknown flag for registry up: " ^ f)
         | pos :: rest ->
             if not (Store.valid_slug pos) then cli_usage ("invalid repo name: " ^ pos)
             else go { acc with ua_names = pos :: acc.ua_names } rest) in
  go init args

type rollback_args = {
  ra_name : string;
  ra_target : string;
  ra_to : string option;
  ra_dry_run : bool;
  ra_format : string;
}

let parse_rollback_args args : (rollback_args, cli_err) result =
  let rec go name target to_ref dry_run fmt_opt args =
    match Db.split_opt_value "--target" args with
    | Some (Error m) -> cli_usage m
    | Some (Ok (v, rest)) ->
        if target <> None then cli_usage "duplicate flag --target"
        else if String.trim v = "" then cli_usage "--target must be non-empty"
        else go name (Some (String.trim v)) to_ref dry_run fmt_opt rest
    | None ->
        (match Db.split_opt_value "--to" args with
         | Some (Error m) -> cli_usage m
         | Some (Ok (v, rest)) ->
             if to_ref <> None then cli_usage "duplicate flag --to"
             else if String.trim v = "" then cli_usage "--to must be non-empty"
             else go name target (Some (String.trim v)) dry_run fmt_opt rest
         | None ->
             (match Db.split_opt_value "--format" args with
              | Some (Error m) -> cli_usage m
              | Some (Ok (v, rest)) ->
                  if fmt_opt <> None then cli_usage "duplicate flag --format"
                  else go name target to_ref dry_run (Some v) rest
              | None ->
                  (match args with
                   | [] ->
                       let* fmt =
                         resolve_fmt_r ~default_tty:"json" ~default_pipe:"json"
                           ~allowed:[ "json"; "table" ] ~stdout_is_tty:false fmt_opt in
                       (match name, target with
                        | None, _ -> cli_usage "registry rollback requires <name> and --target <t>"
                        | _, None -> cli_usage "registry rollback requires --target <t>"
                        | Some n, Some t ->
                            Ok { ra_name = n; ra_target = t; ra_to = to_ref;
                                 ra_dry_run = dry_run; ra_format = fmt })
                   | "--dry-run" :: rest ->
                       if dry_run then cli_usage "duplicate flag --dry-run"
                       else go name target to_ref true fmt_opt rest
                   | f :: _ when is_flag f -> cli_usage ("unknown flag for registry rollback: " ^ f)
                   | pos :: rest ->
                       if name <> None then cli_usage ("unexpected extra positional for registry rollback: " ^ pos)
                       else if not (Store.valid_slug pos) then cli_usage ("invalid repo name: " ^ pos)
                       else go (Some pos) target to_ref dry_run fmt_opt rest))) in
  go None None None false None args

type history_args = {
  ha_name : string option;
  ha_target : string option;
  ha_last : int;
  ha_format : string;
}

let parse_history_args ?(stdout_is_tty = Db.stdout_is_tty ()) args : (history_args, cli_err) result =
  let rec go name target last_opt fmt_opt args =
    match Db.split_opt_value "--target" args with
    | Some (Error m) -> cli_usage m
    | Some (Ok (v, rest)) ->
        if target <> None then cli_usage "duplicate flag --target"
        else if String.trim v = "" then cli_usage "--target must be non-empty"
        else go name (Some (String.trim v)) last_opt fmt_opt rest
    | None ->
        (match Db.split_opt_value "--last" args with
         | Some (Error m) -> cli_usage m
         | Some (Ok (v, rest)) ->
             if last_opt <> None then cli_usage "duplicate flag --last"
             else
               (match int_of_string_opt (String.trim v) with
                | Some n when n > 0 -> go name target (Some n) fmt_opt rest
                | _ -> cli_usage ("--last must be a positive integer, got: " ^ v))
         | None ->
             (match Db.split_opt_value "--format" args with
              | Some (Error m) -> cli_usage m
              | Some (Ok (v, rest)) ->
                  if fmt_opt <> None then cli_usage "duplicate flag --format"
                  else go name target last_opt (Some v) rest
              | None ->
                  (match args with
                   | [] ->
                       let+ fmt = resolve_fmt_r ~allowed:[ "json"; "table" ] ~stdout_is_tty fmt_opt in
                       { ha_name = name; ha_target = target;
                         ha_last = Option.value ~default:20 last_opt; ha_format = fmt }
                   | f :: _ when is_flag f -> cli_usage ("unknown flag for registry history: " ^ f)
                   | pos :: rest ->
                       if name <> None then cli_usage ("unexpected extra positional for registry history: " ^ pos)
                       else if not (Store.valid_slug pos) then cli_usage ("invalid repo name: " ^ pos)
                       else go (Some pos) target last_opt fmt_opt rest))) in
  go None None None None args

(* ---------- Subverb handlers ---------- *)

let do_list args : (int, cli_err) result =
  let* (entry_type, fmt) = parse_list_args args in
  let+ entries = Registry_io.run_list ?entry_type () in
  (match fmt with
   | "table" -> print_string (Registry.format_list_table entries)
   | "list" ->
       print_string (Db.format_list (List.map (fun (e : Registry.registry_entry) -> e.re_name) entries))
   | _ -> print_endline (Yojson.Safe.to_string (Registry.list_to_json entries)));
  0

let do_find args : (int, cli_err) result =
  let* fa = parse_find_args args in
  let+ matches =
    Registry_io.run_find ?query:fa.fa_query ?provides:fa.fa_provides ?entry_type:fa.fa_type () in
  (match fa.fa_format with
   | "table" -> print_string (Registry.format_find_table matches)
   | "list" ->
       print_string (Db.format_list (List.map (fun (m : Registry.find_match) -> m.fm_name) matches))
   | _ ->
       print_endline
         (Yojson.Safe.to_string
            (Registry.find_to_json ~provides_mode:(fa.fa_provides <> None) matches)));
  0

let do_status args : (int, cli_err) result =
  let* sa = parse_status_args args in
  let+ (bdir, pdir, statuses) =
    Registry_io.run_status ~names:sa.sa_names ?entry_type:sa.sa_type ~probe:sa.sa_probe () in
  let all_ok = List.for_all (fun (s : Registry.entry_status) -> s.es_ok) statuses in
  if sa.sa_format = "table" then print_string (Registry.format_status_table statuses)
  else
    print_endline
      (Yojson.Safe.to_string
         (Registry.status_to_json ~probed:sa.sa_probe ~bin_dir:bdir ~pi_ext_dir:pdir statuses));
  if all_ok then 0 else 1

let do_up args : (int, cli_err) result =
  let* (opts, fmt) = parse_up_args args in
  let+ results = Registry_io.run_up ~opts () in
  let all_ok = List.for_all (fun (r : Registry.up_result) -> r.ur_ok) results in
  if fmt = "table" then print_string (Registry.format_up_table results)
  else print_endline (Yojson.Safe.to_string (Registry.up_to_json ~dry_run:opts.uo_dry_run results));
  if all_ok then 0 else 1

let do_rollback args : (int, cli_err) result =
  let* ra = parse_rollback_args args in
  let+ rr =
    Registry_io.run_rollback ~name:ra.ra_name ~target:ra.ra_target
      ~to_ref:ra.ra_to ~dry_run:ra.ra_dry_run ~decider:(Registry_io.current_decider ()) () in
  if ra.ra_format = "table" then print_string (Registry.format_rollback_table rr)
  else print_endline (Yojson.Safe.to_string (Registry.rollback_to_json rr));
  if rr.rr_ok then 0 else 1

let do_history args : (int, cli_err) result =
  let* ha = parse_history_args args in
  let+ rows =
    Registry_io.run_history ?repo_name:ha.ha_name ?target:ha.ha_target ~last:ha.ha_last () in
  if ha.ha_format = "table" then print_string (Registry.format_history_table rows)
  else print_endline (Yojson.Safe.to_string (Registry.history_to_json rows));
  0

let run argv =
  match argv with
  | [] | "-h" :: _ | "--help" :: _ ->
      print_string help_registry; 0
  | "list" :: rest ->
      if List.exists is_help rest then (print_string help_registry; 0)
      else unwrap_cli_result (do_list rest)
  | "find" :: rest ->
      if List.exists is_help rest then (print_string help_registry; 0)
      else unwrap_cli_result (do_find rest)
  | "status" :: rest ->
      if List.exists is_help rest then (print_string help_registry; 0)
      else unwrap_cli_result (do_status rest)
  | "up" :: rest ->
      if List.exists is_help rest then (print_string help_registry; 0)
      else unwrap_cli_result (do_up rest)
  | "rollback" :: rest ->
      if List.exists is_help rest then (print_string help_registry; 0)
      else unwrap_cli_result (do_rollback rest)
  | "history" :: rest ->
      if List.exists is_help rest then (print_string help_registry; 0)
      else unwrap_cli_result (do_history rest)
  | sub :: _ ->
      unwrap_cli_result
        (cli_usage ("unknown registry subcommand: " ^ sub ^ " (expected list|find|status|up|rollback|history)"))
