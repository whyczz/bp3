(* Zero-fork in-process CLI/SQLite control-plane test matrices migrated from
   test/{ticket,repo,db-backup,config,mode,migrate-md}.sh via Bp3_cli.run_captured
   and Migrate_md.migrate_repo. Pure-FS .git/HEAD stubs, zero git/bp3/jq subprocesses. *)
open OUnit2
open Yojson.Safe.Util

let rec rm_rf path =
  if Sys.file_exists path then
    let st = try Some (Unix.lstat path) with Unix.Unix_error _ -> None in
    match st with
    | None -> ()
    | Some { Unix.st_kind = Unix.S_DIR; _ } ->
        (try Unix.chmod path 0o700 with Unix.Unix_error _ -> ());
        (try Array.iter (fun n -> rm_rf (Filename.concat path n)) (Sys.readdir path)
         with Sys_error _ -> ());
        (try Unix.rmdir path with Unix.Unix_error _ -> ())
    | Some _ -> (try Unix.unlink path with Unix.Unix_error _ -> ())

let write_file path content =
  Db.mkdir_p (Filename.dirname path);
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc content)

let with_tmp prefix f =
  let dir = Filename.temp_dir prefix "" in
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> f (Unix.realpath dir))

let init_fake_repo ?(with_plans = true) dir =
  Db.mkdir_p (Filename.concat dir ".git/refs/heads");
  write_file (Filename.concat dir ".git/HEAD") "ref: refs/heads/master\n";
  write_file (Filename.concat dir ".git/refs/heads/master")
    "0123456789abcdef0123456789abcdef01234567\n";
  if with_plans then begin
    Db.mkdir_p (Filename.concat dir "plans");
    write_file (Filename.concat dir "plans/default.yaml")
      "goal_type: default\nmax_cycles: 1\ngrade:\n  required: true\n"
  end

let parse_json label raw =
  try Yojson.Safe.from_string raw
  with Yojson.Json_error msg ->
    assert_failure (Printf.sprintf "%s: invalid JSON (%s): %s" label msg raw)

let cli_ok ~cwd ~env args =
  let r = Bp3_cli.run_captured ~cwd ~env args in
  if r.exit_code <> 0 then
    assert_failure (Printf.sprintf "cli [%s] exit=%d stdout=%s stderr=%s"
      (String.concat " " args) r.exit_code r.stdout r.stderr);
  r

let cli_json ~cwd ~env args =
  let r = cli_ok ~cwd ~env args in
  parse_json (String.concat " " args) r.stdout

let cli_err ~cwd ~env ~want_rc args =
  let r = Bp3_cli.run_captured ~cwd ~env args in
  assert_equal ~printer:string_of_int
    ~msg:(String.concat " " args ^ " out=" ^ r.stdout ^ " err=" ^ r.stderr)
    want_rc r.exit_code;
  let body = if String.trim r.stdout <> "" then r.stdout else r.stderr in
  parse_json (String.concat " " args) body

let project_root () =
  let rec climb d =
    if Sys.file_exists (Filename.concat d "skills")
       && Sys.file_exists (Filename.concat d "context.json")
    then d
    else
      let p = Filename.dirname d in
      if p = d then assert_failure "could not locate bp3 project root"
      else climb p in
  climb (Unix.realpath (Sys.getcwd ()))

(* ---------- 1. ticket.sh matrix ---------- *)
let case_ticket_control_matrix _ =
  with_tmp "bp3-ctl-ticket-" (fun base ->
    let db = Filename.concat base "bp3.sqlite" in
    let home = Filename.concat base "home" in
    let fake_bp3 = Filename.concat base "fake-bp3" in
    let fake_pred = Filename.concat base "fake-predictor" in
    init_fake_repo fake_bp3;
    init_fake_repo fake_pred;
    Db.mkdir_p home;
    let env root = [
      ("BP3_DB", db); ("BP3_ROOT", root); ("HOME", home);
      ("BP3_GLOBAL_HOME", home); ("BP3_COMPLETIONS_DIR", Filename.concat base "comp");
    ] in
    (* -h creates no DB *)
    let h = (cli_ok ~cwd:fake_bp3 ~env:(env fake_bp3) [ "ticket"; "-h" ]).stdout in
    assert_bool "no DB on -h" (not (Sys.file_exists db));
    assert_bool "help mentions unclaim" (Util.contains_sub h "bp3 ticket unclaim");
    (* Register two repos and run full cross-repo ticket lifecycle *)
    ignore (cli_json ~cwd:fake_bp3 ~env:(env fake_bp3) [ "repo"; "add"; fake_bp3; "--name"; "fake-bp3" ]);
    ignore (cli_json ~cwd:fake_pred ~env:(env fake_pred) [ "repo"; "add"; fake_pred; "--name"; "fake-predictor" ]);
    let add = cli_json ~cwd:fake_pred ~env:(env fake_pred)
      [ "ticket"; "add"; "--to"; "fake-bp3"; "--kind"; "bug";
        "--title"; "host desk check fails"; "--body"; "line1\nline2" ] in
    assert_equal (1, "fake-predictor", "fake-bp3", "bug", "open")
      (add |> member "ticket" |> member "id" |> to_int,
       add |> member "ticket" |> member "from_repo" |> to_string,
       add |> member "ticket" |> member "to_repo" |> to_string,
       add |> member "ticket" |> member "kind" |> to_string,
       add |> member "ticket" |> member "status" |> to_string);
    let ltbl = (cli_ok ~cwd:fake_bp3 ~env:(env fake_bp3) [ "ticket"; "list"; "--to"; "fake-bp3"; "--format"; "table" ]).stdout in
    assert_bool "list table" (Util.contains_sub ltbl "fake-bp3" && Util.contains_sub ltbl "host desk check fails");
    let rtbl = (cli_ok ~cwd:fake_bp3 ~env:(env fake_bp3) [ "ticket"; "read"; "1"; "--format"; "table" ]).stdout in
    assert_bool "read table multiline" (Util.contains_sub rtbl "line1" && Util.contains_sub rtbl "line2");
    let c1 = cli_json ~cwd:fake_bp3 ~env:(env fake_bp3) [ "ticket"; "claim"; "1"; "--by"; "worker-a" ] in
    assert_equal ("claimed", "worker-a") (c1 |> member "ticket" |> member "status" |> to_string, c1 |> member "ticket" |> member "claimed_by" |> to_string);
    let u1 = cli_json ~cwd:fake_bp3 ~env:(env fake_bp3) [ "ticket"; "unclaim"; "1"; "--reason"; "handoff" ] in
    assert_equal ("open", `Null, `Null)
      (u1 |> member "ticket" |> member "status" |> to_string,
       u1 |> member "ticket" |> member "claimed_by",
       u1 |> member "ticket" |> member "claimed_at");
    let c2 = cli_json ~cwd:fake_bp3 ~env:(env fake_bp3) [ "ticket"; "claim"; "1"; "--by"; "worker-b" ] in
    assert_equal "worker-b" (c2 |> member "ticket" |> member "claimed_by" |> to_string);
    (* Concurrent/second claim fails E_ALREADY_CLAIMED *)
    let dup_c = cli_err ~cwd:fake_bp3 ~env:(env fake_bp3) ~want_rc:1 [ "ticket"; "claim"; "1"; "--by"; "worker-c" ] in
    assert_equal "E_ALREADY_CLAIMED" (dup_c |> member "error" |> member "code" |> to_string);
    let d1 = cli_json ~cwd:fake_bp3 ~env:(env fake_bp3) [ "ticket"; "done"; "1"; "--reason"; "fixed" ] in
    assert_equal ("done", "fixed") (d1 |> member "ticket" |> member "status" |> to_string, d1 |> member "ticket" |> member "resolution_reason" |> to_string);
    (* Terminal done twice refuses E_ILLEGAL_EDGE with legal_verbs=[] and keeps resolution_reason *)
    let d2 = cli_err ~cwd:fake_bp3 ~env:(env fake_bp3) ~want_rc:1 [ "ticket"; "done"; "1"; "--reason"; "again" ] in
    assert_equal "E_ILLEGAL_EDGE" (d2 |> member "error" |> member "code" |> to_string);
    assert_equal [] (d2 |> member "error" |> member "facts" |> member "legal_verbs" |> to_list);
    assert_equal "fixed" (cli_json ~cwd:fake_bp3 ~env:(env fake_bp3) [ "ticket"; "read"; "1" ] |> member "ticket" |> member "resolution_reason" |> to_string);
    (* Unregistered --to refuses exit 2 E_NOT_FOUND with facts.registered *)
    let unreg = cli_err ~cwd:fake_pred ~env:(env fake_pred) ~want_rc:2 [ "ticket"; "add"; "--to"; "nonexistent"; "--title"; "x" ] in
    assert_equal "E_NOT_FOUND" (unreg |> member "error" |> member "code" |> to_string);
    let reg_names = unreg |> member "error" |> member "facts" |> member "registered" |> to_list |> List.map to_string in
    assert_bool "lists fake-bp3" (List.mem "fake-bp3" reg_names);
    (* Cross-surface consistency: read / list json / list table / db info *)
    let info = cli_json ~cwd:fake_bp3 ~env:(env fake_bp3) [ "db"; "info" ] in
    assert_equal (2, 0, 1)
      (info |> member "counts" |> member "repos" |> to_int,
       info |> member "counts" |> member "tickets_open" |> to_int,
       info |> member "counts" |> member "tickets_total" |> to_int);
    let lall = cli_json ~cwd:fake_bp3 ~env:(env fake_bp3) [ "ticket"; "list"; "--status"; "all" ] in
    assert_equal 1 (List.length (lall |> member "tickets" |> to_list));
    let lall_t = (cli_ok ~cwd:fake_bp3 ~env:(env fake_bp3) [ "ticket"; "list"; "--status"; "all"; "--format"; "table" ]).stdout in
    assert_bool "all table" (Util.contains_sub lall_t "worker-b" && Util.contains_sub lall_t "done"))

(* ---------- 2. repo.sh matrix ---------- *)
let case_repo_control_matrix _ =
  with_tmp "bp3-ctl-repo-" (fun base ->
    let db = Filename.concat base "bp3.sqlite" in
    let home = Filename.concat base "home" in
    let comp = Filename.concat base "comp" in
    let proj = project_root () in
    Db.mkdir_p home;
    let env root = [
      ("BP3_DB", db); ("BP3_ROOT", root); ("HOME", home);
      ("BP3_GLOBAL_HOME", home); ("BP3_COMPLETIONS_DIR", comp);
      ("BP3_TARGET", "");
    ] in
    (* 1. -h creates no DB *)
    let h = (cli_ok ~cwd:proj ~env:(env proj) [ "repo"; "-h" ]).stdout in
    assert_bool "no DB on repo -h" (not (Sys.file_exists db));
    assert_bool "help names add" (Util.contains_sub h "bp3 repo add");
    (* 2. Explicit add + idempotent re-add + cwd default + aliased init preservation *)
    let pred = Filename.concat base "predictor" in
    init_fake_repo pred;
    let r1 = cli_json ~cwd:proj ~env:(env proj) [ "repo"; "add"; pred; "--name"; "predictor" ] in
    assert_equal ("predictor", "host", pred)
      (r1 |> member "repo" |> member "name" |> to_string,
       r1 |> member "repo" |> member "mode" |> to_string,
       r1 |> member "repo" |> member "root_path" |> to_string);
    assert_bool "repo_id > 0" (r1 |> member "repo" |> member "repo_id" |> to_int > 0);
    let r1_again = cli_json ~cwd:proj ~env:(env proj) [ "repo"; "add"; pred ] in
    assert_equal "predictor" (r1_again |> member "repo" |> member "name" |> to_string);
    let cwd_repo = Filename.concat base "cwd-default-app" in
    init_fake_repo cwd_repo;
    let rcwd = cli_json ~cwd:cwd_repo ~env:(env "") [ "repo"; "add" ] in
    assert_equal ("cwd-default-app", cwd_repo)
      (rcwd |> member "repo" |> member "name" |> to_string,
       rcwd |> member "repo" |> member "root_path" |> to_string);
    let aliased = Filename.concat base "aliased-dir" in
    init_fake_repo aliased;
    ignore (cli_json ~cwd:proj ~env:(env proj) [ "repo"; "add"; aliased; "--name"; "custom-alias" ]);
    let init_env tgt = ("BP3_TARGET", tgt) :: List.remove_assoc "BP3_TARGET" (env proj) in
    ignore (cli_ok ~cwd:proj ~env:(init_env aliased) [ "init"; "--harness=claude" ]);
    let names () =
      cli_json ~cwd:proj ~env:(env proj) [ "repo"; "list" ]
      |> member "repos" |> to_list |> List.map (fun r -> r |> member "name" |> to_string) in
    assert_bool "alias kept" (List.mem "custom-alias" (names ()) && not (List.mem "aliased-dir" (names ())));
    (* 3. Duplicate name conflict -> exit 1 E_EXISTS *)
    let other = Filename.concat base "other-app" in
    init_fake_repo other;
    assert_equal "E_EXISTS"
      (cli_err ~cwd:proj ~env:(env proj) ~want_rc:1 [ "repo"; "add"; other; "--name"; "predictor" ]
       |> member "error" |> member "code" |> to_string);
    (* 4. Auto-registration on init and init-repo *)
    let esc = Filename.concat base "esc3" in
    init_fake_repo esc;
    ignore (cli_ok ~cwd:proj ~env:(init_env esc) [ "init"; "--harness=claude" ]);
    assert_bool "esc3 registered" (List.mem "esc3" (names ()));
    let app4 = Filename.concat base "app4" in
    init_fake_repo ~with_plans:false app4;
    ignore (cli_ok ~cwd:app4 ~env:(env app4) [ "init-repo"; "--lifecycle"; "alpha" ]);
    assert_bool "app4 registered" (List.mem "app4" (names ()));
    (* 5. Fail-fast on name collision during init *)
    let dup_esc = Filename.concat base "nested/esc3" in
    init_fake_repo dup_esc;
    let r_dup = Bp3_cli.run_captured ~cwd:proj ~env:(init_env dup_esc) [ "init"; "--harness=claude" ] in
    assert_equal 1 r_dup.exit_code;
    (* 6. Table format + ephemeral /tmp guard + remove + E_NOT_FOUND + non-git dir *)
    let tbl = (cli_ok ~cwd:proj ~env:(env proj) [ "repo"; "list"; "--format"; "table" ]).stdout in
    assert_bool "table columns" (Util.contains_sub tbl "predictor" && Util.contains_sub tbl "esc3");
    let iso_home = Filename.concat base "iso-home" in
    let ephem = Filename.concat base "ephem-probe" in
    Db.mkdir_p iso_home;
    init_fake_repo ~with_plans:false ephem;
    let ephem_env = [ ("BP3_DB", ""); ("XDG_DATA_HOME", ""); ("HOME", iso_home); ("BP3_ROOT", ephem) ] in
    ignore (cli_ok ~cwd:ephem ~env:ephem_env [ "init-repo"; "--lifecycle"; "alpha" ]);
    assert_bool "ephemeral /tmp skipped default DB"
      (not (Sys.file_exists (Filename.concat iso_home ".local/share/bp3/bp3.sqlite")));
    let rm1 = cli_json ~cwd:proj ~env:(env proj) [ "repo"; "remove"; "esc3" ] in
    assert_equal "esc3" (rm1 |> member "removed" |> to_string);
    assert_equal "E_NOT_FOUND"
      (cli_err ~cwd:proj ~env:(env proj) ~want_rc:2 [ "repo"; "remove"; "esc3" ] |> member "error" |> member "code" |> to_string);
    let nogit = Filename.concat base "not-git" in
    Db.mkdir_p nogit;
    assert_equal "E_NOT_FOUND"
      (cli_err ~cwd:proj ~env:(env proj) ~want_rc:2 [ "repo"; "add"; nogit ] |> member "error" |> member "code" |> to_string))

(* ---------- 3. db-backup.sh matrix (sections 1-9) ---------- *)
let case_db_backup_control_matrix _ =
  with_tmp "bp3-ctl-db-" (fun base ->
    let db = Filename.concat base "bp3.sqlite" in
    let fake_home = Filename.concat base "fake-home" in
    Db.mkdir_p fake_home;
    let env ?(bdir = "") ?(db_path = db) () = [
      ("BP3_DB", db_path); ("BP3_BACKUP_DIR", bdir); ("HOME", fake_home);
    ] in
    (* 1. db -h creates no DB *)
    let h = (cli_ok ~cwd:base ~env:(env ()) [ "db"; "-h" ]).stdout in
    assert_bool "no DB on db -h" (not (Sys.file_exists db));
    assert_bool "help mentions verbs"
      (Util.contains_sub h "bp3 db backup" && Util.contains_sub h "bp3 db check" && Util.contains_sub h "bp3 db config");
    (* 2. db check fresh DB (schema v6, integrity ok, foreign_keys ok, read-only on HOME) *)
    let ck = cli_json ~cwd:base ~env:(env ()) [ "db"; "check" ] in
    assert_equal (6, "ok", "ok", 0, 2)
      (ck |> member "schema_version" |> to_int,
       ck |> member "integrity" |> to_string,
       ck |> member "foreign_keys" |> to_string,
       List.length (ck |> member "warnings" |> to_list),
       List.length (ck |> member "sandbox_hint" |> member "allow_rules" |> to_list));
    assert_bool "HOME untouched" (not (Sys.file_exists (Filename.concat fake_home ".gemini/antigravity-cli/settings.json")));
    let ck_t = (cli_ok ~cwd:base ~env:(env ()) [ "db"; "check"; "--format"; "table" ]).stdout in
    assert_bool "check table" (Util.contains_sub ck_t "field" && Util.contains_sub ck_t "integrity");
    (* 3. E_BACKUP_CONFIG when unset or --keep 0 *)
    assert_equal "E_BACKUP_CONFIG"
      (cli_err ~cwd:base ~env:(env ()) ~want_rc:2 [ "db"; "backup" ] |> member "error" |> member "code" |> to_string);
    assert_equal "E_BACKUP_CONFIG"
      (cli_err ~cwd:base ~env:(env ()) ~want_rc:2 [ "db"; "backup"; "--to"; Filename.concat base "b0"; "--keep"; "0" ]
       |> member "error" |> member "code" |> to_string);
    (* 4. db config whitelist CRUD *)
    assert_equal 0 (List.length (cli_json ~cwd:base ~env:(env ()) [ "db"; "config" ] |> member "entries" |> to_assoc));
    let kv_dir = Filename.concat base "kv-backups" in
    assert_equal kv_dir (cli_json ~cwd:base ~env:(env ()) [ "db"; "config"; "set"; "backup_dir"; kv_dir ] |> member "value" |> to_string);
    assert_equal "3" (cli_json ~cwd:base ~env:(env ()) [ "db"; "config"; "set"; "backup_keep"; "3" ] |> member "value" |> to_string);
    assert_equal kv_dir (cli_json ~cwd:base ~env:(env ()) [ "db"; "config"; "get"; "backup_dir" ] |> member "value" |> to_string);
    assert_equal "E_USAGE" (cli_err ~cwd:base ~env:(env ()) ~want_rc:2 [ "db"; "config"; "set"; "unknown_key"; "val" ] |> member "error" |> member "code" |> to_string);
    assert_equal "E_USAGE" (cli_err ~cwd:base ~env:(env ()) ~want_rc:2 [ "db"; "config"; "set"; "backup_keep"; "0" ] |> member "error" |> member "code" |> to_string);
    (* 5. Precedence: kv_config < BP3_BACKUP_DIR < --to; zero -wal/-shm sidecars *)
    let bk_kv = cli_json ~cwd:base ~env:(env ()) [ "db"; "backup" ] in
    assert_equal "ok" (bk_kv |> member "integrity" |> to_string);
    assert_bool "kv snapshot path" (String.starts_with ~prefix:kv_dir (bk_kv |> member "snapshot" |> to_string));
    assert_equal (Filename.concat kv_dir "bp3-latest.sqlite") (bk_kv |> member "latest" |> to_string);
    assert_bool "no wal/shm sidecars"
      (not (Sys.file_exists (Filename.concat kv_dir "bp3-latest.sqlite-wal"))
       && not (Sys.file_exists (Filename.concat kv_dir "bp3-latest.sqlite-shm")));
    let env_dir = Filename.concat base "env-backups" in
    let bk_env = cli_json ~cwd:base ~env:(env ~bdir:env_dir ()) [ "db"; "backup" ] in
    assert_bool "env dir wins" (String.starts_with ~prefix:env_dir (bk_env |> member "snapshot" |> to_string));
    let flag_dir = Filename.concat base "flag-backups" in
    let bk_flag = cli_json ~cwd:base ~env:(env ~bdir:env_dir ()) [ "db"; "backup"; "--to"; flag_dir; "--keep"; "2" ] in
    assert_bool "--to wins" (String.starts_with ~prefix:flag_dir (bk_flag |> member "snapshot" |> to_string));
    (* 6. Daily pruning respects --keep N and keeps non-daily + bp3-latest.sqlite *)
    let pdir = Filename.concat base "prune-backups" in
    Db.mkdir_p pdir;
    List.iter (fun f -> write_file (Filename.concat pdir f) "")
      [ "bp3-2025-01-01.sqlite"; "bp3-2025-01-02.sqlite"; "bp3-2025-01-03.sqlite"; "keep-me.txt" ];
    let bk_p = cli_json ~cwd:base ~env:(env ()) [ "db"; "backup"; "--to"; pdir; "--keep"; "2" ] in
    assert_equal [ "bp3-2025-01-01.sqlite"; "bp3-2025-01-02.sqlite" ]
      (bk_p |> member "pruned" |> to_list |> List.map to_string);
    assert_bool "pruned files gone, kept files intact"
      (not (Sys.file_exists (Filename.concat pdir "bp3-2025-01-01.sqlite"))
       && not (Sys.file_exists (Filename.concat pdir "bp3-2025-01-02.sqlite"))
       && Sys.file_exists (Filename.concat pdir "bp3-2025-01-03.sqlite")
       && Sys.file_exists (Filename.concat pdir "bp3-latest.sqlite")
       && Sys.file_exists (Filename.concat pdir "keep-me.txt"));
    let snap = bk_p |> member "snapshot" |> to_string in
    let sck = cli_json ~cwd:base ~env:(env ~db_path:snap ()) [ "db"; "check" ] in
    assert_equal ("ok", 6) (sck |> member "integrity" |> to_string, sck |> member "schema_version" |> to_int);
    (* 7. Cloud sync warning on check and info *)
    let cloud_db = Filename.concat base "CloudStorage/GoogleDrive/bp3.sqlite" in
    let c_ck = cli_json ~cwd:base ~env:(env ~db_path:cloud_db ()) [ "db"; "check" ] in
    assert_bool "cloud check warning" (List.mem "W_DB_IN_CLOUD_SYNC" (c_ck |> member "warnings" |> to_list |> List.map to_string));
    let c_in = cli_json ~cwd:base ~env:(env ~db_path:cloud_db ()) [ "db"; "info" ] in
    assert_bool "cloud info warning" (List.mem "W_DB_IN_CLOUD_SYNC" (c_in |> member "warnings" |> to_list |> List.map to_string));
    (* 8. E_DB_CORRUPT on damaged DB *)
    let bad_db = Filename.concat base "corrupt.sqlite" in
    write_file bad_db "not-a-sqlite-header-at-all-0123456789";
    assert_equal "E_DB_CORRUPT"
      (cli_err ~cwd:base ~env:(env ~db_path:bad_db ()) ~want_rc:1 [ "db"; "check" ] |> member "error" |> member "code" |> to_string);
    (* 9. Unset config key *)
    let uns = cli_json ~cwd:base ~env:(env ()) [ "db"; "config"; "unset"; "backup_keep" ] in
    assert_equal (true, `Null) (uns |> member "removed" |> to_bool, uns |> member "value"))

(* ---------- 4. config.sh matrix ---------- *)
let case_config_control_matrix _ =
  with_tmp "bp3-ctl-cfg-" (fun base ->
    let repo = Filename.concat base "repo" in
    let db = Filename.concat base "bp3.sqlite" in
    let home = Filename.concat base "home" in
    init_fake_repo repo;
    Db.mkdir_p home;
    let env ?(r = repo) () = [
      ("BP3_DB", db); ("BP3_ROOT", r); ("HOME", home);
      ("BP3_DESKS_DIR", Filename.concat base "desks");
    ] in
    let store = Filename.concat repo ".git/bp3" in
    (* Help + strict argv + zero store writes *)
    assert_bool "config -h" (Util.contains_sub (cli_ok ~cwd:repo ~env:(env ()) [ "config"; "-h" ]).stdout "--format");
    List.iter (fun bad ->
      assert_equal "E_USAGE" (cli_err ~cwd:repo ~env:(env ()) ~want_rc:2 ("config" :: bad) |> member "error" |> member "code" |> to_string))
      [ [ "--source"; "--source" ]; [ "--bogus" ]; [ "--source=1" ];
        [ "--format=json"; "--format"; "table" ]; [ "--format"; "list" ];
        [ "stray" ]; [ "--format"; "xml" ] ];
    assert_equal true (cli_json ~cwd:repo ~env:(env ()) [ "config"; "--format=json" ] |> member "ok" |> to_bool);
    assert_bool "no .git/bp3 created" (not (Sys.file_exists store));
    (* Outside git repo *)
    let nogit = Filename.concat base "nogit" in
    Db.mkdir_p nogit;
    assert_equal "E_NOT_FOUND" (cli_err ~cwd:nogit ~env:(env ~r:"" ()) ~want_rc:1 [ "config" ] |> member "error" |> member "code" |> to_string);
    ignore (cli_ok ~cwd:nogit ~env:(env ~r:"" ()) [ "config"; "-h" ]);
    (* Read-only default view + read-only .git/ sandbox safety *)
    let c0 = cli_json ~cwd:repo ~env:(env ()) [ "config" ] in
    assert_equal ("host", 180, 3, [], `Null)
      (c0 |> member "mode" |> to_string,
       c0 |> member "thresholds" |> member "setup_slow_s" |> to_int,
       c0 |> member "thresholds" |> member "depth_cap" |> to_int,
       c0 |> member "desks" |> to_list,
       c0 |> member "repo_config");
    assert_equal "W_NO_REPO_CONFIG" (List.hd (c0 |> member "warnings" |> to_list) |> member "code" |> to_string);
    assert_bool "config_dir suffix" (Filename.basename (c0 |> member "config_dir" |> to_string) = "bp3");
    assert_bool "still no .git/bp3 or backpack.json"
      (not (Sys.file_exists store) && not (Sys.file_exists (Filename.concat repo "backpack.json")));
    assert_bool "table view" (Util.contains_sub (cli_ok ~cwd:repo ~env:(env ()) [ "config"; "--format"; "table" ]).stdout "thresholds");
    let dotgit = Filename.concat repo ".git" in
    Unix.chmod dotgit 0o500;
    Fun.protect ~finally:(fun () -> Unix.chmod dotgit 0o700) (fun () ->
      assert_equal true (cli_json ~cwd:repo ~env:(env ()) [ "config" ] |> member "ok" |> to_bool));
    (* kv_config threshold honored *)
    ignore (cli_json ~cwd:repo ~env:(env ()) [ "db"; "config"; "set"; "setup_slow_s"; "42" ]);
    assert_equal 42 (cli_json ~cwd:repo ~env:(env ()) [ "config" ] |> member "thresholds" |> member "setup_slow_s" |> to_int);
    (* backpack.json + domains + extended registry fields + context.json + error cases *)
    let bp_path = Filename.concat repo "backpack.json" in
    write_file bp_path
      {|{"version":1,"repo":"demo-repo","lifecycle":"alpha","lifecycle_note":"early alpha","execution":{"gate":"dune test"},"warden":{"grade_wall_s":600},"release":{"target":"master"}}|} ;
    let cb = cli_json ~cwd:repo ~env:(env ()) [ "config" ] in
    assert_equal ("demo-repo", "alpha", "dune test", 600, "master", false, `Null)
      (cb |> member "repo_config" |> member "repo" |> to_string,
       cb |> member "repo_config" |> member "lifecycle" |> to_string,
       cb |> member "repo_config" |> member "execution" |> member "gate" |> to_string,
       cb |> member "repo_config" |> member "warden" |> member "grade_wall_s" |> to_int,
       cb |> member "repo_config" |> member "release" |> member "target" |> to_string,
       cb |> member "context" |> member "present" |> to_bool,
       cb |> member "warnings");
    write_file bp_path
      {|{"version":1,"repo":"demo-repo","lifecycle":"alpha","domains":["llm-tool","web-automation","rich-web-ui"],"tool":{"bin":"dw","skill":"SKILL.md"},"uses_tools":["dewey","margin"]}|} ;
    let cd = cli_json ~cwd:repo ~env:(env ()) [ "config" ] in
    assert_equal [ "llm-tool"; "web-automation"; "rich-web-ui" ]
      (cd |> member "repo_config" |> member "domains" |> to_list |> List.map to_string);
    assert_equal `Null (cd |> member "repo_config" |> member "provides");
    write_file bp_path
      {|{"version":1,"repo":"demo-repo","lifecycle":"alpha","domain":"llm-tool","tool":{"bin":"dw","aliases":["d"],"build":["make","build"],"skills_dir":"skills","pi_extension":"extensions/dw"},"provides":["knowledge:vault"],"requires":["hci:canvas:excalidraw"],"deployment":{"targets":[{"name":"demo","kind":"local_service","trigger":"on_release","deploy_cmd":["make","deploy"],"requires_human_in_beta_prod":false}]}}|} ;
    let ce = cli_json ~cwd:repo ~env:(env ()) [ "config" ] in
    assert_equal [ "knowledge:vault" ] (ce |> member "repo_config" |> member "provides" |> to_list |> List.map to_string);
    assert_equal "demo" (List.hd (ce |> member "repo_config" |> member "deployment" |> member "targets" |> to_list) |> member "name" |> to_string);
    (* context.json valid + forbidden lifecycle + repo mismatch *)
    write_file bp_path {|{"version":1,"repo":"demo-repo","lifecycle":"alpha"}|};
    let ctx_path = Filename.concat repo "context.json" in
    write_file ctx_path
      {|{"version":1,"repo":"demo-repo","summary":"Demo","chapters":{"terms":{"terms":[{"name":"quest","definition":"DAG"},{"name":"chapter","definition":"Sec"}]},"rules":{"languages":[{"name":"ocaml","ext":[".ml"],"files":[],"shebang":[],"runs_in":[],"libs":[]}],"data":{"ext":[".json"],"files":[]},"surfaces":{"bp3_cli":["bp3 q"],"skills":"md","driven_harnesses":["agy"],"forbidden_without_signoff":[]},"rules":[{"id":"r1","severity":"critical","scope":"stack","enforcement":"owner_signoff","text":"Sign"}],"signoffs":[{"date":"2026-12-02","who":"owner","owner_words":"ok","signed":"stack"}]},"grading":{"title":"Grade","gate":{"command":"./scripts/receipt","notes":"run"},"severity_policy":{"needs_fix_on":["critical","major"],"ship_with_followups_on":["minor"]},"rules":[{"id":"g1","severity":"major","scope":"grade","enforcement":"grader","text":"Check"}]},"claims":{"refresh_days":90,"dossier":"docs/dossiers/d.md","claims":[{"id":"c-old","topic":"storage","claim":"Old","sources":[{"label":"R","url":"https://x"}],"checked":"2020-01-01"}],"lessons":[]},"craft":{"rules":[{"id":"craft.railway","scope":"errors","when":"IO","prefer":"Result let*","avoid":"raise","severity":"major","enforcement":"grader"}]}}}|} ;
    let cc = cli_json ~cwd:repo ~env:(env ()) [ "config" ] in
    assert_equal (true, 2, 1, 1, [ "craft.railway" ], [ "c-old" ])
      (cc |> member "context" |> member "present" |> to_bool,
       cc |> member "context" |> member "terms" |> to_int,
       cc |> member "context" |> member "rules" |> to_int,
       cc |> member "context" |> member "craft_rules" |> to_int,
       cc |> member "context" |> member "craft_rule_ids" |> to_list |> List.map to_string,
       cc |> member "context" |> member "stale_claims" |> to_list |> List.map to_string);
    write_file ctx_path (Str.global_replace (Str.regexp_string {|"repo":"demo-repo"|}) {|"repo":"demo-repo","lifecycle":"alpha"|} (
      let ic = open_in_bin ctx_path in Fun.protect ~finally:(fun () -> close_in ic) (fun () -> really_input_string ic (in_channel_length ic))));
    assert_equal "E_INVALID_CONCEPTS" (cli_err ~cwd:repo ~env:(env ()) ~want_rc:1 [ "config" ] |> member "error" |> member "code" |> to_string);
    write_file ctx_path (Str.global_replace (Str.regexp_string {|"repo":"demo-repo","lifecycle":"alpha"|}) {|"repo":"other-repo"|} (
      let ic = open_in_bin ctx_path in Fun.protect ~finally:(fun () -> close_in ic) (fun () -> really_input_string ic (in_channel_length ic))));
    assert_equal "E_INVALID_CONCEPTS" (cli_err ~cwd:repo ~env:(env ()) ~want_rc:1 [ "config" ] |> member "error" |> member "code" |> to_string);
    Sys.remove ctx_path;
    (* Subdirectory without BP3_ROOT resolves git toplevel for config & q icebox r *)
    let sub = Filename.concat repo "sub/nested" in
    Db.mkdir_p sub;
    write_file (Filename.concat repo "docs/icebox/2026-11-27-sub.json")
      {|{"version":1,"slug":"2026-11-27-sub","title":"Sub","status":"frozen","date":"2026-11-27","promoted":null}|} ;
    assert_equal "demo-repo" (cli_json ~cwd:sub ~env:(env ~r:"" ()) [ "config" ] |> member "repo_config" |> member "repo" |> to_string);
    assert_bool "subdir icebox"
      (List.mem "2026-11-27-sub"
        (cli_json ~cwd:sub ~env:(env ~r:"" ()) [ "q"; "icebox"; "r" ] |> member "entries" |> to_list |> List.map (fun e -> e |> member "slug" |> to_string)));
    (* Invalid backpack.json & reserved config slug *)
    write_file bp_path {|{"version":1,"repo":"demo-repo"}|};
    assert_equal "E_INVALID_CONFIG" (cli_err ~cwd:repo ~env:(env ()) ~want_rc:1 [ "config" ] |> member "error" |> member "code" |> to_string);
    write_file bp_path {|{"version":99,"repo":"demo-repo","lifecycle":"alpha"}|};
    assert_equal "E_INVALID_CONFIG" (cli_err ~cwd:repo ~env:(env ()) ~want_rc:1 [ "config" ] |> member "error" |> member "code" |> to_string);
    write_file bp_path {|{"version":1,"repo":"demo-repo","lifecycle":"alpha","grade":{"gate":"make check-full"}}|};
    let lg = cli_err ~cwd:repo ~env:(env ()) ~want_rc:1 [ "config" ] in
    assert_equal "E_INVALID_CONFIG" (lg |> member "error" |> member "code" |> to_string);
    assert_bool "mentions execution" (Util.contains_sub (lg |> member "error" |> member "facts" |> member "detail" |> to_string) "execution");
    Sys.remove bp_path;
    assert_equal "E_USAGE" (cli_err ~cwd:repo ~env:(env ()) ~want_rc:2 [ "q"; "c"; "config" ] |> member "error" |> member "code" |> to_string);
    (* doors.2 --format=val, dup refusal, --format=list on db/repo/ticket *)
    assert_equal true (cli_json ~cwd:repo ~env:(env ()) [ "db"; "info"; "--format=json" ] |> member "ok" |> to_bool);
    assert_bool "db check table" (Util.contains_sub (cli_ok ~cwd:repo ~env:(env ()) [ "db"; "check"; "--format=table" ]).stdout "integrity");
    assert_equal "4" (cli_json ~cwd:repo ~env:(env ()) [ "db"; "config"; "set"; "depth_cap"; "4"; "--format=json" ] |> member "value" |> to_string);
    List.iter (fun bad ->
      assert_equal "E_USAGE" (cli_err ~cwd:repo ~env:(env ()) ~want_rc:2 ("db" :: bad) |> member "error" |> member "code" |> to_string))
      [ [ "info"; "--format=json"; "--format"; "table" ]; [ "info"; "--format"; "list" ];
        [ "check"; "--format=list" ]; [ "config"; "--format=json"; "--format=table" ];
        [ "config"; "set"; "depth_cap"; "5"; "--format"; "list" ] ];
    let extra = Filename.concat base "extra-repo" in
    init_fake_repo extra;
    ignore (cli_json ~cwd:repo ~env:(env ()) [ "repo"; "add"; extra; "--name"; "cfg-repo" ]);
    assert_bool "repo list --format=list" (Util.contains_sub (cli_ok ~cwd:repo ~env:(env ()) [ "repo"; "list"; "--format=list" ]).stdout "cfg-repo");
    assert_equal "E_USAGE" (cli_err ~cwd:repo ~env:(env ()) ~want_rc:2 [ "repo"; "list"; "--format=json"; "--format"; "list" ] |> member "error" |> member "code" |> to_string);
    assert_equal "" (String.trim (cli_ok ~cwd:repo ~env:(env ()) [ "ticket"; "list"; "--to"; "cfg-repo"; "--format=list" ]).stdout);
    let tid = cli_json ~cwd:repo ~env:(env ()) [ "ticket"; "add"; "--to"; "cfg-repo"; "--from"; "cfg-repo"; "--title"; "format list check" ] |> member "ticket" |> member "id" |> to_int |> string_of_int in
    assert_equal tid (String.trim (cli_ok ~cwd:repo ~env:(env ()) [ "ticket"; "list"; "--to"; "cfg-repo"; "--format=list" ]).stdout);
    assert_bool "ticket read table" (Util.contains_sub (cli_ok ~cwd:repo ~env:(env ()) [ "ticket"; "read"; tid; "--format=table" ]).stdout "format list check");
    List.iter (fun bad ->
      assert_equal "E_USAGE" (cli_err ~cwd:repo ~env:(env ()) ~want_rc:2 ("ticket" :: bad) |> member "error" |> member "code" |> to_string))
      [ [ "list"; "--format=json"; "--format"; "table" ]; [ "read"; tid; "--format=list" ];
        [ "read"; tid; "--format"; "json"; "--format=table" ] ])

(* ---------- 5. mode.sh matrix ---------- *)
let case_mode_control_matrix _ =
  with_tmp "bp3-ctl-mode-" (fun base ->
    let proj = project_root () in
    let db = Filename.concat base "bp3.sqlite" in
    let home = Filename.concat base "home" in
    let comp = Filename.concat base "comp" in
    Db.mkdir_p home;
    (* Every source skill in skills/*/ is in core_skills XOR dev_skills; warden in core, trial retired *)
    assert_bool "warden in core_skills" (List.mem "warden" Skills.core_skills);
    assert_bool "trial retired from dev_skills" (not (List.mem "trial" Skills.dev_skills));
    let skill_dirs = Sys.readdir (Filename.concat proj "skills") |> Array.to_list
      |> List.filter (fun n -> Sys.is_directory (Filename.concat (Filename.concat proj "skills") n)) in
    List.iter (fun id ->
      let n = (if List.mem id Skills.core_skills then 1 else 0) + (if List.mem id Skills.dev_skills then 1 else 0) in
      assert_equal ~msg:("skill set partition: " ^ id) 1 n) skill_dirs;
    let env root tgt = [
      ("BP3_DB", db); ("BP3_ROOT", root); ("BP3_TARGET", tgt);
      ("HOME", home); ("BP3_GLOBAL_HOME", home); ("BP3_COMPLETIONS_DIR", comp);
    ] in
    (* --mode rejected naming derivation on quest & skills doors *)
    List.iter (fun args ->
      let r = Bp3_cli.run_captured ~cwd:proj ~env:(env proj "") args in
      assert_bool ("rejected: " ^ String.concat " " args) (r.exit_code <> 0);
      assert_bool ("mentions derivation: " ^ r.stdout ^ r.stderr)
        (Util.contains_sub (r.stdout ^ r.stderr) "derived from the repo"))
      [ [ "q"; "g1"; "u"; "n1"; "handoff"; "--mode"; "host"; "--reason"; "x" ];
        [ "skills"; "install"; "--mode"; "host" ];
        [ "skills"; "check"; "--mode=self" ] ];
    (* Host repo derives host; skills install writes CORE globally and ZERO files in host *)
    let host = Filename.concat base "host" in
    init_fake_repo host;
    assert_equal "host" (cli_json ~cwd:host ~env:(env host "") [ "config" ] |> member "mode" |> to_string);
    ignore (cli_ok ~cwd:proj ~env:(env proj host) [ "skills"; "install"; "--harness=all" ]);
    List.iter (fun id ->
      assert_bool ("global agy " ^ id) (Sys.file_exists (Filename.concat home (".gemini/config/skills/" ^ id ^ "/SKILL.md")));
      assert_bool ("global claude " ^ id) (Sys.file_exists (Filename.concat home (".claude/skills/" ^ id ^ "/SKILL.md")));
      assert_bool ("global pi " ^ id) (Sys.file_exists (Filename.concat home (".pi/agent/skills/" ^ id ^ "/SKILL.md")));
      assert_bool ("global codex " ^ id) (Sys.file_exists (Filename.concat home (".codex/skills/" ^ id ^ "/SKILL.md")));
      assert_bool ("global muse " ^ id) (Sys.file_exists (Filename.concat home (".muse/skills/" ^ id ^ "/SKILL.md"))))
      Skills.core_skills;
    List.iter (fun id ->
      assert_bool ("no dev globally " ^ id) (not (Sys.file_exists (Filename.concat home (".gemini/config/skills/" ^ id)))))
      Skills.dev_skills;
    List.iter (fun rel ->
      assert_bool ("host clean " ^ rel) (not (Sys.file_exists (Filename.concat host rel))))
      [ ".agents"; ".claude"; ".pi"; ".muse" ];
    let claude_h = Yojson.Safe.from_file (Filename.concat home ".claude/settings.json") in
    assert_equal "bp3 q hooks || true"
      (claude_h |> member "hooks" |> member "SessionStart" |> index 0 |> member "hooks" |> index 0 |> member "command" |> to_string);
    let agy_h = Yojson.Safe.from_file (Filename.concat home ".gemini/config/hooks.json") in
    assert_equal "bp3 q hooks || true"
      (agy_h |> member "bp3" |> member "SessionStart" |> index 0 |> member "command" |> to_string);
    (* Self fixture derives self; renders ONLY dev_skills locally *)
    let self = Filename.concat base "self" in
    init_fake_repo self;
    write_file (Filename.concat self "src/quest/.keep") "";
    write_file (Filename.concat self "bin/bp3") "#!/bin/sh\n";
    assert_equal "self" (cli_json ~cwd:self ~env:(env self "") [ "config" ] |> member "mode" |> to_string);
    ignore (cli_ok ~cwd:proj ~env:(env proj self) [ "skills"; "install"; "--harness=muse" ]);
    List.iter (fun id ->
      assert_bool ("self local dev " ^ id) (Sys.file_exists (Filename.concat self (".agents/skills/" ^ id ^ "/SKILL.md"))))
      Skills.dev_skills;
    List.iter (fun id ->
      assert_bool ("self no local core " ^ id) (not (Sys.file_exists (Filename.concat self (".agents/skills/" ^ id)))))
      Skills.core_skills;
    let muse_h = Yojson.Safe.from_file (Filename.concat home ".muse/hooks.json") in
    assert_equal "bp3 q hooks || true"
      (muse_h |> member "hooks" |> member "SessionStart" |> index 0 |> member "hooks" |> index 0 |> member "command" |> to_string))

(* ---------- 6. migrate-md.sh matrix (sections 1-4) ---------- *)
let case_migrate_md_control_matrix _ =
  with_tmp "bp3-ctl-mig-" (fun base ->
    let repo = Filename.concat base "sample" in
    let db = Filename.concat base "bp3.sqlite" in
    let home = Filename.concat base "home" in
    init_fake_repo repo;
    Db.mkdir_p home;
    write_file (Filename.concat repo "backpack.json")
      {|{"version":1,"repo":"sample","lifecycle":"alpha","execution":{"gate":"make check-full"}}|} ;
    write_file (Filename.concat repo "CONSTRAINTS.md")
      "# Constraints\n\nOCaml and Bash only for sample repo.\n\n| 2026-11-20 | owner | keep stack small | stack: OCaml + Bash |\n";
    write_file (Filename.concat repo "GRADING.md")
      "# Grading gate\n\n```sh\nmake check-full\n```\n\n1. Zero flaky tests.\n2. Clean git tree.\n";
    write_file (Filename.concat repo "CONTEXT.md") "# Context\n\nDated external notes.\n";
    write_file (Filename.concat repo "docs/concepts.json")
      {|{"version":1,"repo":"sample","summary":"Sample repo domain glossary.","terms":[{"name":"widget","definition":"A sample domain entity."}]}|} ;
    write_file (Filename.concat repo "docs/quests/2026-11-20-alpha/QUEST.md")
      "---\nstatus: landed\ndate: 2026-11-20\nbump: minor\n---\n\n# Alpha Quest\n\n**TL;DR**\nShip alpha feature.\n\n## Notes\nPreserved verbatim prose.\n";
    write_file (Filename.concat repo "docs/quests/2026-11-20-alpha/nodes/node-core-1/NODE.md")
      "---\nnode: core.1\nkind: code\nlane: standard\n---\n\n# core.1 - alpha core\n\n## TL;DR\nBuild alpha core.\n\n## Acceptance gates\n- make check passes\n";
    write_file (Filename.concat repo "docs/quests/2026-11-20-alpha/LOG.md") "# Log\n\n## 2026-11-20\nImplemented alpha core.\n";
    write_file (Filename.concat repo "docs/quests/2026-11-20-alpha/FEEDBACK.md") "---\ndate: 2026-11-21\n---\n\n# Feedback\nClean run.\n";
    write_file (Filename.concat repo "docs/quests/2026-11-20-alpha/ICEBOX.md") "---\nstatus: promoted\ndate: 2026-11-19\n---\n\n# Alpha Idea\nFrozen earlier.\n";
    write_file (Filename.concat repo "docs/quests/2026-11-25-hybrid/quest.json")
      {|{"version":1,"quest":"2026-11-25-hybrid","title":"Hybrid JSON Title","tldr":"Keep hand-authored JSON fields.","bump":"patch","chapters":{"nodes":[{"id":"node-h-1","node":"h.1","title":"Keep Node Title","kind":"code","lane":"standard","depends_on":[],"intent":"Keep intent.","output":"src/h.ml","acceptance":{"objective":"Keep obj","prove_by":["make check"],"done_when":"Green"}}]}}|} ;
    write_file (Filename.concat repo "docs/quests/2026-11-25-hybrid/QUEST.md")
      "---\nstatus: proposed\ndate: 2026-11-25\n---\n\n# Hybrid MD Title\nLegacy prose to keep.\n";
    write_file (Filename.concat repo "docs/quests/2026-11-25-hybrid/nodes/node-h-1/NODE.md") "# Node MD\nLegacy node prose.\n";
    write_file (Filename.concat repo "docs/icebox/README.md") "# Icebox\nKeep README.md untouched.\n";
    write_file (Filename.concat repo "docs/icebox/2026-11-18-future.md")
      "---\nstatus: frozen\ndate: 2026-11-18\npromoted: null\n---\n\n# Future Idea\nWait for v2.\n";
    (* 1. --dry-run writes 0 and deletes 0 *)
    let dry = Migrate_md.migrate_repo ~repo_root:repo ~dry_run:true ~delete_md:true ~include_root:true in
    assert_equal (true, true, 1, 1, 1, 1)
      (dry |> member "ok" |> to_bool,
       dry |> member "dry_run" |> to_bool,
       dry |> member "counts" |> member "quests_converted" |> to_int,
       dry |> member "counts" |> member "quests_merged" |> to_int,
       dry |> member "counts" |> member "icebox_entries_converted" |> to_int,
       dry |> member "counts" |> member "root_context_converted" |> to_int);
    assert_bool "dry-run untouched"
      (not (Sys.file_exists (Filename.concat repo "context.json"))
       && not (Sys.file_exists (Filename.concat repo "docs/quests/2026-11-20-alpha/quest.json"))
       && Sys.file_exists (Filename.concat repo "CONSTRAINTS.md"));
    (* 2. Real run with --include-root --delete-md *)
    let r1 = Migrate_md.migrate_repo ~repo_root:repo ~dry_run:false ~delete_md:true ~include_root:true in
    assert_bool "wrote and deleted"
      (r1 |> member "ok" |> to_bool
       && r1 |> member "counts" |> member "files_written" |> to_int > 0
       && r1 |> member "counts" |> member "files_deleted" |> to_int > 0);
    List.iter (fun rel ->
      assert_bool ("deleted " ^ rel) (not (Sys.file_exists (Filename.concat repo rel))))
      [ "CONSTRAINTS.md"; "GRADING.md"; "CONTEXT.md"; "docs/concepts.json";
        "docs/quests/2026-11-20-alpha/QUEST.md"; "docs/quests/2026-11-20-alpha/nodes/node-core-1/NODE.md";
        "docs/quests/2026-11-20-alpha/LOG.md"; "docs/quests/2026-11-20-alpha/FEEDBACK.md";
        "docs/quests/2026-11-20-alpha/ICEBOX.md"; "docs/quests/2026-11-25-hybrid/QUEST.md";
        "docs/icebox/2026-11-18-future.md" ];
    assert_bool "README kept" (Sys.file_exists (Filename.concat repo "docs/icebox/README.md"));
    let qa = Yojson.Safe.from_file (Filename.concat repo "docs/quests/2026-11-20-alpha/quest.json") in
    assert_bool "alpha verbatim prose" (Util.contains_sub (qa |> member "chapters" |> member "shape" |> member "legacy_markdown" |> to_string) "Preserved verbatim prose.");
    ignore (Yojson.Safe.from_file (Filename.concat repo "docs/quests/2026-11-20-alpha/log.json"));
    ignore (Yojson.Safe.from_file (Filename.concat repo "docs/quests/2026-11-20-alpha/feedback.json"));
    ignore (Yojson.Safe.from_file (Filename.concat repo "docs/quests/2026-11-20-alpha/icebox.json"));
    ignore (Yojson.Safe.from_file (Filename.concat repo "docs/icebox/2026-11-18-future.json"));
    let qh = Yojson.Safe.from_file (Filename.concat repo "docs/quests/2026-11-25-hybrid/quest.json") in
    assert_equal ("Hybrid JSON Title", "proposed") (qh |> member "title" |> to_string, qh |> member "status" |> to_string);
    assert_bool "hybrid quest prose" (Util.contains_sub (qh |> member "chapters" |> member "shape" |> member "legacy_markdown" |> to_string) "Legacy prose to keep.");
    assert_bool "hybrid node prose" (Util.contains_sub (qh |> member "chapters" |> member "nodes" |> index 0 |> member "legacy_markdown" |> to_string) "Legacy node prose.");
    let ctx = Yojson.Safe.from_file (Filename.concat repo "context.json") in
    assert_equal ("sample", "widget")
      (ctx |> member "repo" |> to_string,
       ctx |> member "chapters" |> member "terms" |> member "terms" |> index 0 |> member "name" |> to_string);
    assert_bool "context legacy sections"
      (Util.contains_sub (ctx |> member "chapters" |> member "rules" |> member "legacy_markdown" |> to_string) "OCaml and Bash only"
       && Util.contains_sub (ctx |> member "chapters" |> member "grading" |> member "legacy_markdown" |> to_string) "Zero flaky tests"
       && Util.contains_sub (ctx |> member "chapters" |> member "claims" |> member "legacy_markdown" |> to_string) "Dated external notes");
    (* bp3 config validates migrated context.json *)
    let env = [ ("BP3_DB", db); ("BP3_ROOT", repo); ("HOME", home) ] in
    let cfg = cli_json ~cwd:repo ~env [ "config" ] in
    assert_equal (true, "sample", 1)
      (cfg |> member "context" |> member "present" |> to_bool,
       cfg |> member "context" |> member "repo" |> to_string,
       cfg |> member "context" |> member "terms" |> to_int);
    (* 3. Second run is byte-identical no-op *)
    let r2 = Migrate_md.migrate_repo ~repo_root:repo ~dry_run:false ~delete_md:true ~include_root:true in
    assert_equal (0, 0)
      (r2 |> member "counts" |> member "files_written" |> to_int,
       r2 |> member "counts" |> member "files_deleted" |> to_int);
    (* 4. Two-step --include-root then --include-root --delete-md *)
    let repo2 = Filename.concat base "two-step" in
    Db.mkdir_p repo2;
    write_file (Filename.concat repo2 "backpack.json") {|{"version":1,"repo":"twostep","lifecycle":"alpha"}|};
    write_file (Filename.concat repo2 "CONSTRAINTS.md") "# Constraints\nTwo-step fixture.\n";
    let s1 = Migrate_md.migrate_repo ~repo_root:repo2 ~dry_run:false ~delete_md:false ~include_root:true in
    assert_equal (1, 0)
      (s1 |> member "counts" |> member "root_context_converted" |> to_int,
       s1 |> member "counts" |> member "files_deleted" |> to_int);
    assert_bool "both present after step1"
      (Sys.file_exists (Filename.concat repo2 "context.json") && Sys.file_exists (Filename.concat repo2 "CONSTRAINTS.md"));
    let s2 = Migrate_md.migrate_repo ~repo_root:repo2 ~dry_run:false ~delete_md:true ~include_root:true in
    assert_equal (0, 1)
      (s2 |> member "counts" |> member "files_written" |> to_int,
       s2 |> member "counts" |> member "files_deleted" |> to_int);
    assert_bool "deleted after step2" (not (Sys.file_exists (Filename.concat repo2 "CONSTRAINTS.md"))))

let () =
  run_test_tt_main
    ("cli_control" >::: [
       "case_ticket_control_matrix" >:: case_ticket_control_matrix;
       "case_repo_control_matrix" >:: case_repo_control_matrix;
       "case_db_backup_control_matrix" >:: case_db_backup_control_matrix;
       "case_config_control_matrix" >:: case_config_control_matrix;
       "case_mode_control_matrix" >:: case_mode_control_matrix;
       "case_migrate_md_control_matrix" >:: case_migrate_md_control_matrix;
     ])
