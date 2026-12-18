(* db_cli — CLI door for `bp3 db` (info, backup, check, config).
   Returns an int exit code directly so main.ml dispatches in one line
   with zero dependency on bp3_quest. *)

let help_text =
  {|bp3 db — machine-local SQLite control-plane store.

Usage:
  bp3 db info [--format json|table]                   show resolved DB path, schema version, journal mode, counts
  bp3 db backup [--to <dir>] [--keep N]               create verified VACUUM INTO snapshot + daily pruning
  bp3 db check [--format json|table]                  verify integrity, foreign keys, warnings, and sandbox hint
  bp3 db config [get <k> | set <k> <v> | unset <k>] [--format json|table]
                                                      read/write whitelisted machine-global config keys
  bp3 db -h | --help                                  show this help (never touches or creates the DB)

Config keys:
  backup_dir      default snapshot directory for `bp3 db backup`
  backup_keep     daily snapshots retained by `bp3 db backup` (integer >= 1, default 14)
  setup_slow_s    setup slow-threshold in seconds (integer >= 1)
  depth_cap       hierarchy depth cap (integer >= 1)

Environment:
  BP3_DB          override SQLite file path (wins over XDG_DATA_HOME / HOME)
  BP3_BACKUP_DIR  override backup directory (between --to and kv_config.backup_dir)
  XDG_DATA_HOME   base data dir -> $XDG_DATA_HOME/bp3/bp3.sqlite
  HOME            fallback -> $HOME/.local/share/bp3/bp3.sqlite

Exit codes:
  0  ok
  1  DB or integrity error (E_DB_ERROR, E_DB_CORRUPT)
  2  usage or backup-config error (E_USAGE, E_BACKUP_CONFIG)
|}

let is_help = function "-h" | "--help" -> true | _ -> false

let parse_format_only ?(default_tty = "table") ?(default_pipe = "json")
    ?(stdout_is_tty = Db.stdout_is_tty ()) args =
  let rec loop fmt_opt args =
    match Db.split_opt_value "--format" args with
    | Some (Error msg) -> Db.usage msg
    | Some (Ok (v, rest)) ->
        if fmt_opt <> None then Db.usage "duplicate flag --format";
        loop (Some v) rest
    | None -> (
        match args with
        | [] -> (
            match
              Db.resolve_format ~default_tty ~default_pipe ~allowed:[ "json"; "table" ]
                ~stdout_is_tty fmt_opt
            with
            | Ok fmt -> fmt
            | Error msg -> Db.usage msg)
        | f :: _ when String.length f >= 2 && f.[0] = '-' && f.[1] = '-' ->
            Db.usage ("unknown flag: " ^ f)
        | stray :: _ -> Db.usage ("stray positional: " ^ stray))
  in
  loop None args

let parse_backup_flags args =
  let rec loop to_dir keep = function
    | [] -> (to_dir, keep)
    | "--to" :: v :: rest ->
        if to_dir <> None then Db.usage "duplicate flag --to";
        if String.trim v = "" then Db.backup_config_err "--to cannot be empty";
        loop (Some v) keep rest
    | [ "--to" ] -> Db.usage "--to needs a value"
    | "--keep" :: v :: rest ->
        if keep <> None then Db.usage "duplicate flag --keep";
        (match int_of_string_opt v with
         | Some n -> loop to_dir (Some n) rest
         | None -> Db.usage ("--keep must be an integer: " ^ v))
    | [ "--keep" ] -> Db.usage "--keep needs a value"
    | f :: _ when String.length f >= 2 && f.[0] = '-' && f.[1] = '-' ->
        Db.usage ("unknown flag: " ^ f)
    | stray :: _ -> Db.usage ("stray positional: " ^ stray)
  in
  loop None None args

let format_info_table (i : Db.db_info) =
  let warn_str =
    match i.warnings with [] -> "none" | ws -> String.concat "," ws
  in
  Db.format_table [ "field"; "value" ]
    [
      [ "db_path"; i.db_path ];
      [ "schema_version"; string_of_int i.schema_version ];
      [ "journal_mode"; i.journal_mode ];
      [ "warnings"; warn_str ];
      [ "repos"; string_of_int i.counts.repos ];
      [ "tickets_open"; string_of_int i.counts.tickets_open ];
      [ "tickets_total"; string_of_int i.counts.tickets_total ];
      [ "quests"; string_of_int i.counts.quests ];
      [ "nodes"; string_of_int i.counts.nodes ];
      [ "ledger_events"; string_of_int i.counts.ledger_events ];
      [ "metrics"; string_of_int i.counts.metrics ];
    ]

let format_check_table (c : Db_backup.check_result) =
  let warn_str =
    match c.ck_warnings with [] -> "none" | ws -> String.concat "," ws
  in
  let hint_str = Yojson.Safe.to_string c.ck_sandbox_hint in
  Db.format_table [ "field"; "value" ]
    [
      [ "db_path"; c.ck_path ];
      [ "schema_version"; string_of_int c.ck_schema_version ];
      [ "integrity"; c.ck_integrity ];
      [ "foreign_keys"; c.ck_foreign_keys ];
      [ "warnings"; warn_str ];
      [ "repos"; string_of_int c.ck_counts.repos ];
      [ "quests"; string_of_int c.ck_counts.quests ];
      [ "nodes"; string_of_int c.ck_counts.nodes ];
      [ "ledger_events"; string_of_int c.ck_counts.ledger_events ];
      [ "metrics"; string_of_int c.ck_counts.metrics ];
      [ "sandbox_hint"; hint_str ];
    ]

let format_config_table entries =
  let rows = List.map (fun (k, v, ts) -> [ k; v; ts ]) entries in
  Db.format_table [ "key"; "value"; "updated_at" ] rows

let run_config ?db_path = function
  | h :: _ when is_help h ->
      print_string help_text;
      0
  | "get" :: k :: rest ->
      let fmt = parse_format_only rest in
      let v_opt = Kv_config.get ?db_path k in
      (match fmt with
       | "table" ->
           print_string
             (Db.format_table [ "key"; "value" ]
                [ [ k; Option.value ~default:"(unset)" v_opt ] ])
       | _ ->
           let v_json = match v_opt with Some v -> Db.json_str v | None -> `Null in
           print_endline
             (Yojson.Safe.to_string
                (`Assoc [ ("ok", `Bool true); ("key", Db.json_str k); ("value", v_json) ])));
      0
  | [ "get" ] -> Db.usage "db config get needs <key>"
  | "set" :: k :: v :: rest ->
      let fmt = parse_format_only ~default_tty:"json" ~default_pipe:"json" rest in
      let saved = Kv_config.set ?db_path k v in
      (match fmt with
       | "table" ->
           print_string (Db.format_table [ "key"; "value" ] [ [ k; saved ] ])
       | _ ->
           print_endline
             (Yojson.Safe.to_string
                (`Assoc
                   [ ("ok", `Bool true); ("key", Db.json_str k); ("value", Db.json_str saved) ])));
      0
  | "set" :: ([] | [ _ ]) -> Db.usage "db config set needs <key> <value>"
  | "unset" :: k :: rest ->
      let fmt = parse_format_only ~default_tty:"json" ~default_pipe:"json" rest in
      let removed = Kv_config.unset ?db_path k in
      (match fmt with
       | "table" ->
           print_string
             (Db.format_table [ "key"; "removed" ] [ [ k; string_of_bool removed ] ])
       | _ ->
           print_endline
             (Yojson.Safe.to_string
                (`Assoc
                   [
                     ("ok", `Bool true);
                     ("key", Db.json_str k);
                     ("value", `Null);
                     ("removed", `Bool removed);
                   ])));
      0
  | [ "unset" ] -> Db.usage "db config unset needs <key>"
  | rest ->
      let fmt = parse_format_only rest in
      let entries = Kv_config.list ?db_path () in
      (match fmt with
       | "table" -> print_string (format_config_table entries)
       | _ ->
           let assoc = List.map (fun (k, v, _) -> (k, Db.json_str v)) entries in
           print_endline
             (Yojson.Safe.to_string
                (`Assoc [ ("ok", `Bool true); ("entries", `Assoc assoc) ])));
      0

let emit_result to_json format_tbl fmt = function
  | Ok v ->
      (match fmt with
       | "table" -> print_string (format_tbl v)
       | _ -> print_endline (Yojson.Safe.to_string (to_json v)));
      0
  | Error (code, json) ->
      print_endline (Yojson.Safe.to_string json);
      code

let run_inner ?db_path = function
  | [] -> Db.usage "db needs a subcommand: info, backup, check, config (see bp3 db -h)"
  | h :: _ when is_help h ->
      print_string help_text;
      0
  | ("info" | "backup" | "check" | "config") :: rest when List.exists is_help rest ->
      print_string help_text;
      0
  | "info" :: rest ->
      let fmt = parse_format_only rest in
      let i = Db.info ?path:db_path () in
      (match fmt with
       | "table" -> print_string (format_info_table i)
       | _ -> print_endline (Yojson.Safe.to_string (Db.info_json i)));
      0
  | "backup" :: rest ->
      let to_dir, keep = parse_backup_flags rest in
      let res = Db_backup.backup ?path:db_path ?to_dir ?keep () in
      emit_result Db_backup.backup_result_json (fun _ -> "") "json" res
  | "check" :: rest ->
      let fmt = parse_format_only rest in
      let res = Db_backup.check ?path:db_path () in
      emit_result Db_backup.check_result_json format_check_table fmt res
  | "config" :: rest -> run_config ?db_path rest
  | sub :: _ ->
      Db.usage ("unknown db subcommand: " ^ sub ^ " (expected: info, backup, check, config)")

let run ?db_path args =
  try run_inner ?db_path args
  with Db.Error (code, json) ->
    print_endline (Yojson.Safe.to_string json);
    code
