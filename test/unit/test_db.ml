(* Unit tests for src/db/ (bp3_db: schema v2, kv_config, db_backup, db_cli).
   case_ = named example or boundary, law_ = QCheck2 property. *)
open OUnit2

let with_temp_dir f =
  let d = Filename.temp_dir "bp3-test-db." "" in
  let rec rm_rf p =
    match Unix.lstat p with
    | { Unix.st_kind = Unix.S_DIR; _ } ->
        Array.iter
          (fun e -> rm_rf (Filename.concat p e))
          (try Sys.readdir p with Sys_error _ -> [||]);
        (try Unix.rmdir p with Unix.Unix_error _ -> ())
    | _ -> (try Unix.unlink p with Unix.Unix_error _ -> ())
    | exception Unix.Unix_error _ -> ()
  in
  Fun.protect ~finally:(fun () -> rm_rf d) (fun () -> f d)

let capture_stdout f =
  let r, w = Unix.pipe () in
  let saved = Unix.dup Unix.stdout in
  flush stdout;
  Unix.dup2 w Unix.stdout;
  Unix.close w;
  let res =
    Fun.protect
      ~finally:(fun () ->
        flush stdout;
        Unix.dup2 saved Unix.stdout;
        Unix.close saved)
      f
  in
  let ic = Unix.in_channel_of_descr r in
  let out = Fun.protect ~finally:(fun () -> close_in ic) (fun () -> In_channel.input_all ic) in
  (res, out)

let case_fresh_init_and_idempotent_reopen _ =
  with_temp_dir (fun d ->
      let p = Filename.concat (Filename.concat d "nested") "bp3.sqlite" in
      let i1 = Db.info ~path:p () in
      assert_equal ~printer:Fun.id p i1.db_path;
      assert_equal ~printer:string_of_int 7 i1.schema_version;
      assert_equal ~printer:Fun.id "wal" i1.journal_mode;
      assert_equal ~printer:string_of_int 0 i1.repos_count;
      assert_equal ~printer:string_of_int 0 i1.tickets_open;
      assert_equal ~printer:string_of_int 0 i1.tickets_total;
      assert_equal ~printer:string_of_int 0 i1.counts.quests;
      assert_equal ~printer:string_of_int 0 i1.counts.nodes;
      assert_equal ~printer:string_of_int 0 i1.counts.ledger_events;
      assert_equal ~printer:string_of_int 0 i1.counts.metrics;
      assert_equal [] i1.warnings;
      (* Re-opening an already-migrated DB is idempotent. *)
      let i2 = Db.info ~path:p () in
      assert_equal ~printer:string_of_int 7 i2.schema_version;
      assert_equal ~printer:Fun.id "wal" i2.journal_mode)

let case_v1_to_v2_migration_preserves_rows_and_prunes_ephemeral _ =
  with_temp_dir (fun d ->
      let p = Filename.concat d "legacy-v1.sqlite" in
      let self_repo = Filename.concat d "fake-bp3" in
      Unix.mkdir self_repo 0o755;
      Unix.mkdir (Filename.concat self_repo "src") 0o755;
      Unix.mkdir (Filename.concat self_repo "src/quest") 0o755;
      Unix.mkdir (Filename.concat self_repo "bin") 0o755;
      let oc = open_out (Filename.concat self_repo "bin/bp3") in
      close_out oc;
      let raw = Sqlite3.db_open p in
      Fun.protect
        ~finally:(fun () -> ignore (Sqlite3.db_close raw))
        (fun () ->
          let v1_ddl =
            {|
CREATE TABLE repos (
  name         TEXT PRIMARY KEY,
  root_path    TEXT NOT NULL UNIQUE,
  added_at     TEXT NOT NULL,
  last_seen_at TEXT NOT NULL
);
CREATE TABLE tickets (
  id                INTEGER PRIMARY KEY AUTOINCREMENT,
  from_repo         TEXT NOT NULL,
  to_repo           TEXT NOT NULL,
  kind              TEXT NOT NULL CHECK (kind IN ('bug', 'feature', 'note')),
  title             TEXT NOT NULL,
  body              TEXT NOT NULL DEFAULT '',
  status            TEXT NOT NULL CHECK (status IN ('open', 'claimed', 'done', 'dismissed')),
  claimed_by        TEXT,
  claimed_at        TEXT,
  resolved_at       TEXT,
  resolution_reason TEXT,
  created_at        TEXT NOT NULL
);
PRAGMA user_version = 1;
|}
          in
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw v1_ddl);
          Db.exec_params raw
            "INSERT INTO repos (name, root_path, added_at, last_seen_at) VALUES (?, ?, ?, ?);"
            [
              Sqlite3.Data.TEXT "bp3";
              Sqlite3.Data.TEXT "/Users/example/m/bp3";
              Sqlite3.Data.TEXT "2026-11-24T00:00:00Z";
              Sqlite3.Data.TEXT "2026-12-01T00:00:00Z";
            ];
          Db.exec_params raw
            "INSERT INTO repos (name, root_path, added_at, last_seen_at) VALUES (?, ?, ?, ?);"
            [
              Sqlite3.Data.TEXT "esc3";
              Sqlite3.Data.TEXT "/Users/example/m/esc3";
              Sqlite3.Data.TEXT "2026-11-24T00:00:00Z";
              Sqlite3.Data.TEXT "2026-12-02T00:00:00Z";
            ];
          (* Stale ephemeral probes that v1->v2 must delete *)
          Db.exec_params raw
            "INSERT INTO repos (name, root_path, added_at, last_seen_at) VALUES (?, ?, ?, ?);"
            [
              Sqlite3.Data.TEXT "probe-tmp";
              Sqlite3.Data.TEXT "/tmp/bp3-probe-123";
              Sqlite3.Data.TEXT "2026-11-25T00:00:00Z";
              Sqlite3.Data.TEXT "2026-11-25T00:00:00Z";
            ];
          Db.exec_params raw
            "INSERT INTO repos (name, root_path, added_at, last_seen_at) VALUES (?, ?, ?, ?);"
            [
              Sqlite3.Data.TEXT "probe-var";
              Sqlite3.Data.TEXT "/private/var/folders/xx/yy/T/scratch";
              Sqlite3.Data.TEXT "2026-11-25T00:00:00Z";
              Sqlite3.Data.TEXT "2026-11-25T00:00:00Z";
            ];
          (* Existing ticket must survive untouched *)
          Db.exec_params raw
            "INSERT INTO tickets (from_repo, to_repo, kind, title, body, status, created_at) \
             VALUES ('esc3', 'bp3', 'bug', 'survive v2', 'important', 'open', '2026-12-01T00:00:00Z');"
            []);
      (* Trigger v1 -> v6 migration via Db.info *)
      let info = Db.info ~path:p () in
      assert_equal ~printer:string_of_int 7 info.schema_version;
      assert_equal ~printer:string_of_int 2 info.repos_count;
      assert_equal ~printer:string_of_int 1 info.tickets_open;
      assert_equal ~printer:string_of_int 1 info.tickets_total;
      let repos = Repo_store.list ~db_path:p () in
      assert_equal ~printer:(String.concat ",") [ "bp3"; "esc3" ]
        (List.map (fun (r : Repo_store.repo) -> r.name) repos);
      List.iter
        (fun (r : Repo_store.repo) ->
          assert_bool "repo_id > 0" (r.repo_id > 0);
          assert_bool "mode is self or host" (r.mode = "self" || r.mode = "host"))
        repos;
      (* Verify detect_mode_fs distinguishes self vs host *)
      assert_equal ~printer:Fun.id "self" (Db.detect_mode_fs self_repo);
      assert_equal ~printer:Fun.id "host" (Db.detect_mode_fs d);
      (* Verify v2 tables exist and pass check *)
      match Db_backup.check ~path:p () with
      | Error (_, j) -> assert_failure ("check failed: " ^ Yojson.Safe.to_string j)
      | Ok ck ->
          assert_equal ~printer:string_of_int 7 ck.ck_schema_version;
          assert_equal ~printer:Fun.id "ok" ck.ck_integrity;
          assert_equal ~printer:Fun.id "ok" ck.ck_foreign_keys)

let case_forward_schema_version_refuses_with_db_error _ =
  with_temp_dir (fun d ->
      let p = Filename.concat d "future.sqlite" in
      ignore (Db.info ~path:p ());
      let raw = Sqlite3.db_open p in
      Fun.protect
        ~finally:(fun () -> ignore (Sqlite3.db_close raw))
        (fun () -> assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw "PRAGMA user_version = 99;"));
      match Db.info ~path:p () with
      | _ -> assert_failure "expected E_DB_ERROR for schema v99"
      | exception Db.Error (code, json) ->
          assert_equal ~printer:string_of_int 1 code;
          let err_code = Yojson.Safe.Util.(json |> member "error" |> member "code" |> to_string) in
          assert_equal ~printer:Fun.id "E_DB_ERROR" err_code)

let case_unwritable_parent_path_refuses_with_db_error _ =
  with_temp_dir (fun d ->
      let blocker = Filename.concat d "file-not-dir" in
      let oc = open_out blocker in
      close_out oc;
      let bad_db = Filename.concat blocker "bp3.sqlite" in
      match Db.info ~path:bad_db () with
      | _ -> assert_failure "expected E_DB_ERROR when parent is a regular file"
      | exception Db.Error (code, json) ->
          assert_equal ~printer:string_of_int 1 code;
          let err_code = Yojson.Safe.Util.(json |> member "error" |> member "code" |> to_string) in
          assert_equal ~printer:Fun.id "E_DB_ERROR" err_code)

let case_kv_config_whitelist_and_crud _ =
  with_temp_dir (fun d ->
      let p = Filename.concat d "kv.sqlite" in
      assert_equal None (Kv_config.get ~db_path:p "backup_dir");
      let saved = Kv_config.set ~db_path:p "backup_dir" "/tmp/my-backups" in
      assert_equal ~printer:Fun.id "/tmp/my-backups" saved;
      assert_equal (Some "/tmp/my-backups") (Kv_config.get ~db_path:p "backup_dir");
      ignore (Kv_config.set ~db_path:p "backup_keep" "7");
      ignore (Kv_config.set ~db_path:p "setup_slow_s" "42");
      ignore (Kv_config.set ~db_path:p "depth_cap" "5");
      let all = Kv_config.list ~db_path:p () in
      assert_equal ~printer:string_of_int 4 (List.length all);
      assert_bool "unset existing returns true" (Kv_config.unset ~db_path:p "depth_cap");
      assert_bool "unset missing returns false" (not (Kv_config.unset ~db_path:p "depth_cap"));
      (* Unknown key -> E_USAGE *)
      (match Kv_config.set ~db_path:p "rogue_key" "1" with
       | _ -> assert_failure "expected E_USAGE on unknown key"
       | exception Db.Error (code, json) ->
           assert_equal ~printer:string_of_int 2 code;
           assert_equal ~printer:Fun.id "E_USAGE"
             Yojson.Safe.Util.(json |> member "error" |> member "code" |> to_string));
      (* Invalid integer -> E_USAGE *)
      (match Kv_config.set ~db_path:p "backup_keep" "0" with
       | _ -> assert_failure "expected E_USAGE on backup_keep=0"
       | exception Db.Error (code, json) ->
           assert_equal ~printer:string_of_int 2 code;
           assert_equal ~printer:Fun.id "E_USAGE"
             Yojson.Safe.Util.(json |> member "error" |> member "code" |> to_string));
      (* Empty backup_dir -> E_USAGE *)
      match Kv_config.set ~db_path:p "backup_dir" "   " with
      | _ -> assert_failure "expected E_USAGE on empty backup_dir"
      | exception Db.Error (code, json) ->
          assert_equal ~printer:string_of_int 2 code;
          assert_equal ~printer:Fun.id "E_USAGE"
            Yojson.Safe.Util.(json |> member "error" |> member "code" |> to_string))

let case_backup_check_corrupt_and_cloud_warning _ =
  with_temp_dir (fun d ->
      let p = Filename.concat d "live.sqlite" in
      let bdir = Filename.concat d "backups" in
      ignore (Kv_config.set ~db_path:p "backup_dir" bdir);
      (* Cloud sync detection *)
      assert_bool "iCloud CloudDocs detected"
        (Db.is_cloud_sync_path "/Users/x/Library/Mobile Documents/com~apple~CloudDocs/bp3.sqlite");
      assert_bool "Google Drive CloudStorage detected"
        (Db.is_cloud_sync_path "/Users/x/Library/CloudStorage/GoogleDrive-a/bp3.sqlite");
      assert_bool "Local path not cloud"
        (not (Db.is_cloud_sync_path "/Users/x/.local/share/bp3/bp3.sqlite"));
      (* Healthy backup *)
      (match Db_backup.backup ~path:p ~keep:2 () with
       | Error (_, j) -> assert_failure ("backup failed: " ^ Yojson.Safe.to_string j)
       | Ok r ->
           assert_bool "snapshot exists" (Sys.file_exists r.bk_snapshot);
           assert_bool "latest exists" (Sys.file_exists r.bk_latest);
           assert_bool "bytes > 0" (r.bk_bytes > 0);
           assert_bool "no -wal sidecar" (not (Sys.file_exists (r.bk_snapshot ^ "-wal")));
           assert_bool "no -shm sidecar" (not (Sys.file_exists (r.bk_snapshot ^ "-shm"))));
      (* Corrupt file -> E_DB_CORRUPT *)
      let corrupt = Filename.concat d "corrupt.sqlite" in
      let oc = open_out_bin corrupt in
      output_string oc "this is definitely not a valid sqlite database file!";
      close_out oc;
      (match Db_backup.check ~path:corrupt () with
       | Ok _ -> assert_failure "expected E_DB_CORRUPT on corrupt file"
       | Error (code, json) ->
           assert_equal ~printer:string_of_int 1 code;
           assert_equal ~printer:Fun.id "E_DB_CORRUPT"
             Yojson.Safe.Util.(json |> member "error" |> member "code" |> to_string));
      (* Foreign-key violation -> E_DB_CORRUPT *)
      let fk_bad = Filename.concat d "fk-bad.sqlite" in
      ignore (Db.info ~path:fk_bad ());
      let raw = Sqlite3.db_open fk_bad in
      Fun.protect
        ~finally:(fun () -> ignore (Sqlite3.db_close raw))
        (fun () ->
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw "PRAGMA foreign_keys = OFF;");
          assert_equal Sqlite3.Rc.OK
            (Sqlite3.exec raw
               "INSERT INTO quests (repo_id, slug, goal_type, status, depends_on_json, started_at, created_at) \
                VALUES (999, 'orphan', 'default', 'active', '[]', '2026-12-05T00:00:00Z', '2026-12-05T00:00:00Z');"));
      match Db_backup.check ~path:fk_bad () with
      | Ok _ -> assert_failure "expected E_DB_CORRUPT on foreign key violation"
      | Error (code, json) ->
          assert_equal ~printer:string_of_int 1 code;
          assert_equal ~printer:Fun.id "E_DB_CORRUPT"
            Yojson.Safe.Util.(json |> member "error" |> member "code" |> to_string))

let case_cli_help_never_creates_db_file _ =
  with_temp_dir (fun d ->
      let p = Filename.concat d "untouched.sqlite" in
      let rc, out = capture_stdout (fun () -> Db_cli.run ~db_path:p [ "-h" ]) in
      assert_equal ~printer:string_of_int 0 rc;
      assert_bool "help mentions bp3 db info" (String.length out > 20);
      assert_bool "db file must not exist after -h" (not (Sys.file_exists p)))

let case_cli_info_check_config_and_usage_errors _ =
  with_temp_dir (fun d ->
      let p = Filename.concat d "cli.sqlite" in
      let rc, out = capture_stdout (fun () -> Db_cli.run ~db_path:p [ "info" ]) in
      assert_equal ~printer:string_of_int 0 rc;
      let j = Yojson.Safe.from_string out in
      assert_bool "ok true" Yojson.Safe.Util.(j |> member "ok" |> to_bool);
      assert_equal ~printer:string_of_int 7 Yojson.Safe.Util.(j |> member "schema_version" |> to_int);
      assert_equal ~printer:Fun.id "wal" Yojson.Safe.Util.(j |> member "journal_mode" |> to_string);
      let rc_t, out_t = capture_stdout (fun () -> Db_cli.run ~db_path:p [ "info"; "--format"; "table" ]) in
      assert_equal ~printer:string_of_int 0 rc_t;
      assert_bool "table header" (String.starts_with ~prefix:"field" out_t);
      let rc_ck, out_ck = capture_stdout (fun () -> Db_cli.run ~db_path:p [ "check" ]) in
      assert_equal ~printer:string_of_int 0 rc_ck;
      let jck = Yojson.Safe.from_string out_ck in
      assert_equal ~printer:Fun.id "ok" Yojson.Safe.Util.(jck |> member "integrity" |> to_string);
      assert_equal ~printer:Fun.id "ok" Yojson.Safe.Util.(jck |> member "foreign_keys" |> to_string);
      let rc_bad, out_bad = capture_stdout (fun () -> Db_cli.run ~db_path:p [ "info"; "--bogus" ]) in
      assert_equal ~printer:string_of_int 2 rc_bad;
      let jb = Yojson.Safe.from_string out_bad in
      assert_equal ~printer:Fun.id "E_USAGE" Yojson.Safe.Util.(jb |> member "error" |> member "code" |> to_string))

let case_slugify_and_reserved_slugs _ =
  assert_equal (Ok "my-app") (Db.slugify "My_App");
  assert_equal (Ok "project-with-spaces") (Db.slugify "project with spaces");
  assert_equal (Ok "bp3-v2") (Db.slugify "  BP3.v2!! ");
  (match Db.slugify "---" with Error _ -> () | Ok s -> assert_failure ("unexpected ok: " ^ s));
  List.iter
    (fun s -> assert_bool ("reserved: " ^ s) (List.mem s Store.reserved_slugs))
    [ "db"; "repo"; "ticket" ]

let law_resolve_path_precedence =
  let open QCheck2.Gen in
  let opt_path =
    oneof
      [
        return None;
        return (Some "");
        map (fun s -> Some ("/" ^ s)) (string_size ~gen:(char_range 'a' 'z') (int_range 1 8));
      ]
  in
  QCheck2.Test.make ~count:200 ~name:"law_resolve_path_precedence"
    (triple opt_path opt_path opt_path)
    (fun (bp3_db, xdg_data_home, home) ->
      let got = Db.resolve_path_of ~bp3_db ~xdg_data_home ~home in
      match bp3_db with
      | Some p when p <> "" -> got = p
      | _ -> (
          match xdg_data_home with
          | Some x when x <> "" -> got = x ^ "/bp3/bp3.sqlite"
          | _ ->
              let h = match home with Some h when h <> "" -> h | _ -> "." in
              got = h ^ "/.local/share/bp3/bp3.sqlite"))

let law_daily_snapshot_pruning_safety =
  let open QCheck2.Gen in
  let daily_gen =
    let* y = int_range 2024 2027 in
    let* m = int_range 1 12 in
    let* d = int_range 1 28 in
    return (Printf.sprintf "bp3-%04d-%02d-%02d.sqlite" y m d)
  in
  let non_daily_gen =
    oneof
      [
        return "bp3-latest.sqlite";
        return "notes.txt";
        return "bp3-2026-12-05.sqlite-wal";
        return "bp3-2026-12-05.sqlite.bak";
        return "bp3-2026-12-5.sqlite";
        return "other-2026-12-05.sqlite";
      ]
  in
  let entries_gen =
    let* dailies = list_size (int_range 0 12) daily_gen in
    let* others = list_size (int_range 0 6) non_daily_gen in
    let uniq = List.sort_uniq String.compare (dailies @ others) in
    return uniq
  in
  QCheck2.Test.make ~count:250 ~name:"law_daily_snapshot_pruning_safety"
    (pair (int_range 1 8) entries_gen)
    (fun (keep, entries) ->
      let pruned = Db_backup.select_pruned_snapshots ~keep entries in
      let all_daily = List.filter Db_backup.is_daily_snapshot_name entries in
      let expected_pruned_count = max 0 (List.length all_daily - keep) in
      (* 1. Never prunes non-daily files (including bp3-latest.sqlite). *)
      let only_daily = List.for_all Db_backup.is_daily_snapshot_name pruned in
      (* 2. Exact count pruned. *)
      let right_count = List.length pruned = expected_pruned_count in
      (* 3. Every kept daily snapshot is strictly newer than every pruned snapshot. *)
      let kept_daily =
        List.filter (fun x -> not (List.mem x pruned)) all_daily
      in
      let strictly_older =
        List.for_all
          (fun p -> List.for_all (fun k -> String.compare p k < 0) kept_daily)
          pruned
      in
      only_daily && right_count && strictly_older)

let case_v2_to_v3_migration_preserves_data_and_adds_v3_tables _ =
  with_temp_dir (fun d ->
      let p = Filename.concat d "legacy-v2.sqlite" in
      let raw = Sqlite3.db_open p in
      Fun.protect
        ~finally:(fun () -> ignore (Sqlite3.db_close raw))
        (fun () ->
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v2_base_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v2_new_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw "PRAGMA user_version = 2;");
          Db.exec_params raw
            "INSERT INTO repos (name, root_path, mode, added_at, last_seen_at) VALUES (?, ?, ?, ?, ?);"
            [
              Sqlite3.Data.TEXT "bp3";
              Sqlite3.Data.TEXT "/Users/example/m/bp3";
              Sqlite3.Data.TEXT "self";
              Sqlite3.Data.TEXT "2026-12-05T00:00:00Z";
              Sqlite3.Data.TEXT "2026-12-05T00:00:00Z";
            ];
          Db.exec_params raw
            "INSERT INTO kv_config (key, value, updated_at) VALUES (?, ?, ?);"
            [
              Sqlite3.Data.TEXT "backup_keep";
              Sqlite3.Data.TEXT "7";
              Sqlite3.Data.TEXT "2026-12-05T00:00:00Z";
            ];
          let rid = Db.query_int raw "SELECT repo_id FROM repos WHERE name = 'bp3';" [] in
          Db.exec_params raw
            "INSERT INTO quests (repo_id, slug, map_slug, goal_type, status, depends_on_json, started_at, created_at) \
             VALUES (?, 'q-keep', NULL, 'default', 'active', '[]', '2026-12-05T00:00:00Z', '2026-12-05T00:00:00Z');"
            [ Sqlite3.Data.INT (Int64.of_int rid) ]);
      let info = Db.info ~path:p () in
      assert_equal ~printer:string_of_int 7 info.schema_version;
      assert_equal ~printer:string_of_int 1 info.repos_count;
      assert_equal ~printer:string_of_int 1 info.counts.quests;
      Db.with_db ~path:p (fun db ->
          assert_equal (Some "7") (Kv_config.get_in db "backup_keep");
          List.iter
            (fun tbl ->
              let n =
                Db.query_int db
                  "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = ?;"
                  [ Sqlite3.Data.TEXT tbl ] in
              assert_equal ~msg:("missing migrated table: " ^ tbl) ~printer:string_of_int 1 n)
            [ "maps"; "map_events"; "scratchpad_entries"; "quest_sessions"; "desks"; "red_ink_events"; "deployments"; "release_acks" ]))

let case_v3_to_v4_migration_preserves_data_and_adds_red_ink_events _ =
  with_temp_dir (fun d ->
      let p = Filename.concat d "legacy-v3.sqlite" in
      let raw = Sqlite3.db_open p in
      Fun.protect
        ~finally:(fun () -> ignore (Sqlite3.db_close raw))
        (fun () ->
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v2_base_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v2_new_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v3_new_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw "PRAGMA user_version = 3;");
          Db.exec_params raw
            "INSERT INTO repos (name, root_path, mode, added_at, last_seen_at) VALUES (?, ?, ?, ?, ?);"
            [
              Sqlite3.Data.TEXT "bp3";
              Sqlite3.Data.TEXT "/Users/example/m/bp3";
              Sqlite3.Data.TEXT "self";
              Sqlite3.Data.TEXT "2026-12-06T00:00:00Z";
              Sqlite3.Data.TEXT "2026-12-06T00:00:00Z";
            ];
          let rid = Db.query_int raw "SELECT repo_id FROM repos WHERE name = 'bp3';" [] in
          Db.exec_params raw
            "INSERT INTO maps (repo_id, slug, status, map_branch, current_wave, started_at) \
             VALUES (?, 'keep-map', 'active', 'map/keep-map', 1, '2026-12-06T00:00:00Z');"
            [ Sqlite3.Data.INT (Int64.of_int rid) ]);
      let info = Db.info ~path:p () in
      assert_equal ~printer:string_of_int 7 info.schema_version;
      assert_equal ~printer:string_of_int 1 info.repos_count;
      Db.with_db ~path:p (fun db ->
          assert_equal ~printer:string_of_int 1
            (Db.query_int db "SELECT COUNT(*) FROM maps WHERE slug = 'keep-map';" []);
          assert_equal ~printer:string_of_int 1
            (Db.query_int db
               "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'red_ink_events';"
               []);
          assert_equal ~printer:string_of_int 1
            (Db.query_int db
               "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'deployments';"
               []);
          assert_equal ~printer:string_of_int 1
            (Db.query_int db
               "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'release_acks';"
               [])))

let case_v4_to_v5_migration_preserves_data_and_enforces_deployments_checks _ =
  with_temp_dir (fun d ->
      let p = Filename.concat d "legacy-v4.sqlite" in
      let raw = Sqlite3.db_open p in
      Fun.protect
        ~finally:(fun () -> ignore (Sqlite3.db_close raw))
        (fun () ->
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v2_base_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v2_new_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v3_new_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v4_new_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw "PRAGMA user_version = 4;");
          Db.exec_params raw
            "INSERT INTO repos (name, root_path, mode, added_at, last_seen_at) VALUES (?, ?, ?, ?, ?);"
            [
              Sqlite3.Data.TEXT "predictor";
              Sqlite3.Data.TEXT "/Users/example/m/predictor";
              Sqlite3.Data.TEXT "host";
              Sqlite3.Data.TEXT "2026-12-12T00:00:00Z";
              Sqlite3.Data.TEXT "2026-12-12T00:00:00Z";
            ];
          let rid = Db.query_int raw "SELECT repo_id FROM repos WHERE name = 'predictor';" [] in
          Db.exec_params raw
            "INSERT INTO red_ink_events (repo_id, target_kind, target_slug, seq, kind, slice, ts) \
             VALUES (?, 'quest', 'q-keep', 1, 'start', 'shape', '2026-12-12T00:00:00Z');"
            [ Sqlite3.Data.INT (Int64.of_int rid) ]);
      let info = Db.info ~path:p () in
      assert_equal ~printer:string_of_int 7 info.schema_version;
      assert_equal ~printer:string_of_int 1 info.repos_count;
      Db.with_db ~path:p (fun db ->
          assert_equal ~printer:string_of_int 1
            (Db.query_int db "SELECT COUNT(*) FROM red_ink_events WHERE target_slug = 'q-keep';" []);
          let rid = Db.query_int db "SELECT repo_id FROM repos WHERE name = 'predictor';" [] in
          Db.exec_params db
            "INSERT INTO deployments (repo_id, target, kind, ref_tag, commit_sha, status, exit_code, triggered_by, detail, created_at) \
             VALUES (?, 'demo', 'local_service', 'v0.1.0', 'abc1234', 'ok', 0, 'registry_up', 'ok', '2026-12-12T00:00:00Z');"
            [ Sqlite3.Data.INT (Int64.of_int rid) ];
          assert_equal ~printer:string_of_int 1
            (Db.query_int db "SELECT COUNT(*) FROM deployments WHERE target = 'demo';" []);
          (* CHECK constraint rejects invalid kind *)
          (match
             Db.exec_params db
               "INSERT INTO deployments (repo_id, target, kind, status, exit_code, triggered_by, created_at) \
                VALUES (?, 'demo', 'bogus_kind', 'ok', 0, 'registry_up', '2026-12-12T00:00:00Z');"
               [ Sqlite3.Data.INT (Int64.of_int rid) ]
           with
           | () -> assert_failure "expected CHECK violation on bogus kind"
           | exception Db.Error (1, _) -> ());
          (* CHECK constraint rejects invalid status *)
          (match
             Db.exec_params db
               "INSERT INTO deployments (repo_id, target, kind, status, exit_code, triggered_by, created_at) \
                VALUES (?, 'demo', 'local_tool', 'unknown_status', 0, 'registry_up', '2026-12-12T00:00:00Z');"
               [ Sqlite3.Data.INT (Int64.of_int rid) ]
           with
           | () -> assert_failure "expected CHECK violation on bogus status"
           | exception Db.Error (1, _) -> ())))

let case_v5_to_v6_migration_and_release_acks_claim_rollback _ =
  with_temp_dir (fun d ->
      let p = Filename.concat d "legacy-v5.sqlite" in
      let raw = Sqlite3.db_open p in
      Fun.protect
        ~finally:(fun () -> ignore (Sqlite3.db_close raw))
        (fun () ->
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v2_base_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v2_new_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v3_new_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v4_new_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v5_new_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw "PRAGMA user_version = 5;");
          Db.exec_params raw
            "INSERT INTO repos (name, root_path, mode, added_at, last_seen_at) VALUES (?, ?, ?, ?, ?);"
            [
              Sqlite3.Data.TEXT "bp3";
              Sqlite3.Data.TEXT "/Users/example/m/bp3";
              Sqlite3.Data.TEXT "self";
              Sqlite3.Data.TEXT "2026-12-18T00:00:00Z";
              Sqlite3.Data.TEXT "2026-12-18T00:00:00Z";
            ]);
      let info = Db.info ~path:p () in
      assert_equal ~printer:string_of_int 7 info.schema_version;
      Db.with_db ~path:p (fun db ->
          let rid = Db.query_int db "SELECT repo_id FROM repos WHERE name = 'bp3';" [] in
          let rec1 = {
            Db.ra_repo_id = rid;
            ra_session_id = "sess-123";
            ra_turn_step = 42;
            ra_preview_digest = "0123456789abcdef0123456789abcdef";
            ra_approver = "human";
            ra_executor_decider = "agent";
            ra_executor_harness = "pi";
            ra_executor_model = "gpt-5";
            ra_mode = "quest";
            ra_target_id = "2026-12-18-demo";
            ra_release_tag = Some "v0.54.0";
            ra_created_at = "2026-12-18T12:00:00Z";
          } in
          let row_id =
            match Db.claim_release_ack_in db rec1 with
            | Ok id -> id
            | Error _ -> assert_failure "expected first claim_release_ack_in to succeed" in
          (* Duplicate (repo_id, session_id, turn_step) fails Replay even with different preview_digest *)
          let dup = { rec1 with ra_preview_digest = "fedcba9876543210fedcba9876543210" } in
          (match Db.claim_release_ack_in db dup with
           | Error `Replay -> ()
           | Ok _ -> assert_failure "expected Replay on duplicate (repo_id, session_id, turn_step)"
           | Error (`Db_err m) -> assert_failure ("unexpected Db_err: " ^ m));
          (* Rollback clears pre-CAS row so retry succeeds *)
          Db.rollback_release_ack_in db ~row_id;
          let row_id2 =
            match Db.claim_release_ack_in db rec1 with
            | Ok id -> id
            | Error _ -> assert_failure "expected claim after rollback to succeed" in
          assert_bool "new row id > 0" (row_id2 > 0);
          (* Different turn_step with same preview_digest succeeds (no UNIQUE on preview_digest) *)
          let step2 = { rec1 with ra_turn_step = 43 } in
          (match Db.claim_release_ack_in db step2 with
           | Ok id -> assert_bool "second step id > 0" (id > 0)
           | Error _ -> assert_failure "expected different turn_step to succeed");
          (* Verify separate approver/executor fields persisted *)
          let approver =
            Db.query_str db "SELECT approver FROM release_acks WHERE id = ?;"
              [ Sqlite3.Data.INT (Int64.of_int row_id2) ] in
          let exec_dec =
            Db.query_str db "SELECT executor_decider FROM release_acks WHERE id = ?;"
              [ Sqlite3.Data.INT (Int64.of_int row_id2) ] in
          assert_equal ~printer:Fun.id "human" approver;
          assert_equal ~printer:Fun.id "agent" exec_dec))

let case_v6_to_v7_migration_adds_tickets_auto_land_default_zero _ =
  with_temp_dir (fun d ->
      let p = Filename.concat d "legacy-v6.sqlite" in
      let raw = Sqlite3.db_open p in
      Fun.protect
        ~finally:(fun () -> ignore (Sqlite3.db_close raw))
        (fun () ->
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v2_base_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v2_new_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v3_new_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v4_new_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v5_new_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v6_new_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw "PRAGMA user_version = 6;");
          Db.exec_params raw
            "INSERT INTO tickets (from_repo, to_repo, kind, title, body, status, created_at) \
             VALUES ('bp3', 'bp3', 'bug', 'legacy ticket', '', 'open', '2026-12-28T00:00:00Z');"
            []);
      let info = Db.info ~path:p () in
      assert_equal ~printer:string_of_int 7 info.schema_version;
      Db.with_db ~path:p (fun db ->
          let al = Db.query_int db "SELECT auto_land FROM tickets WHERE title = 'legacy ticket';" [] in
          assert_equal ~printer:string_of_int 0 al))

let case_self_mode_schema_migration_guard _ =
  let shared = "/Users/example/.local/share/bp3/bp3.sqlite" in
  let dev_exe = "/Users/example/m/bp3/_build/default/src/quest/main.exe" in
  let desk_exe = "/tmp/bp3-desks/bp3-abc/quests/q/bin/bp3" in
  let installed_exe = "/Users/example/.local/bin/bp3" in
  assert_bool "blocks unguarded self-mode upgrade via BP3_SELF_ROOT"
    (Db.should_block_self_schema_migrate
       ~db_path:shared ~default_path:shared ~bp3_db_env:None
       ~self_root:(Some "/Users/example/m/bp3") ~exe_path:installed_exe
       ~allow_migrate:false ~cur_ver:4 ~target_ver:5 ());
  assert_bool "blocks unguarded _build dev exe even without BP3_SELF_ROOT"
    (Db.should_block_self_schema_migrate
       ~db_path:shared ~default_path:shared ~bp3_db_env:None
       ~self_root:None ~exe_path:dev_exe
       ~allow_migrate:false ~cur_ver:4 ~target_ver:5 ());
  assert_bool "blocks unguarded /tmp/bp3-desks exe"
    (Db.should_block_self_schema_migrate
       ~db_path:shared ~default_path:shared ~bp3_db_env:None
       ~self_root:None ~exe_path:desk_exe
       ~allow_migrate:false ~cur_ver:4 ~target_ver:5 ());
  assert_bool "allows installed binary without self_root"
    (not
       (Db.should_block_self_schema_migrate
          ~db_path:shared ~default_path:shared ~bp3_db_env:None
          ~self_root:None ~exe_path:installed_exe
          ~allow_migrate:false ~cur_ver:4 ~target_ver:5 ()));
  assert_bool "allows explicit BP3_ALLOW_SCHEMA_MIGRATE=1"
    (not
       (Db.should_block_self_schema_migrate
          ~db_path:shared ~default_path:shared ~bp3_db_env:None
          ~self_root:(Some "/Users/example/m/bp3") ~exe_path:dev_exe
          ~allow_migrate:true ~cur_ver:4 ~target_ver:5 ()));
  assert_bool "allows explicit BP3_DB override"
    (not
       (Db.should_block_self_schema_migrate
          ~db_path:shared ~default_path:shared ~bp3_db_env:(Some shared)
          ~self_root:(Some "/Users/example/m/bp3") ~exe_path:dev_exe
          ~allow_migrate:false ~cur_ver:4 ~target_ver:5 ()));
  assert_bool "allows non-default explicit path"
    (not
       (Db.should_block_self_schema_migrate
          ~db_path:"/Users/example/custom.sqlite" ~default_path:shared ~bp3_db_env:None
          ~self_root:(Some "/Users/example/m/bp3") ~exe_path:dev_exe
          ~allow_migrate:false ~cur_ver:4 ~target_ver:5 ()));
  assert_bool "allows ephemeral /tmp path"
    (not
       (Db.should_block_self_schema_migrate
          ~db_path:"/tmp/scratch.sqlite" ~default_path:"/tmp/scratch.sqlite" ~bp3_db_env:None
          ~self_root:(Some "/Users/example/m/bp3") ~exe_path:dev_exe
          ~allow_migrate:false ~cur_ver:4 ~target_ver:5 ()));
  assert_bool "allows fresh init (cur_ver = 0)"
    (not
       (Db.should_block_self_schema_migrate
          ~db_path:shared ~default_path:shared ~bp3_db_env:None
          ~self_root:(Some "/Users/example/m/bp3") ~exe_path:dev_exe
          ~allow_migrate:false ~cur_ver:0 ~target_ver:5 ()));
  assert_bool "allows already-current schema"
    (not
       (Db.should_block_self_schema_migrate
          ~db_path:shared ~default_path:shared ~bp3_db_env:None
          ~self_root:(Some "/Users/example/m/bp3") ~exe_path:dev_exe
          ~allow_migrate:false ~cur_ver:5 ~target_ver:5 ()));
  assert_bool "allow_schema_migrate_of_env parses 1/true"
    (Db.allow_schema_migrate_of_env (Some "1")
     && Db.allow_schema_migrate_of_env (Some "true")
     && Db.allow_schema_migrate_of_env (Some " TRUE ")
     && not (Db.allow_schema_migrate_of_env None)
     && not (Db.allow_schema_migrate_of_env (Some ""))
     && not (Db.allow_schema_migrate_of_env (Some "0")));
  (* Real SQLite v4->v5 refusal & opt-in via Db.migrate_with *)
  with_temp_dir (fun d ->
      let p = Filename.concat d "shared-v4.sqlite" in
      let raw = Sqlite3.db_open p in
      Fun.protect
        ~finally:(fun () -> ignore (Sqlite3.db_close raw))
        (fun () ->
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v2_base_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v2_new_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v3_new_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw Db.schema_v4_new_tables_sql);
          assert_equal Sqlite3.Rc.OK (Sqlite3.exec raw "PRAGMA user_version = 4;");
          (match
             Db.migrate_with ~db_path:p ~default_path:p ~bp3_db_env:None
               ~self_root:(Some "/Users/example/m/bp3") ~exe_path:dev_exe
               ~allow_migrate:false ~ephemeral_check:(fun _ -> false) raw
           with
           | () -> assert_failure "expected E_DB_ERROR refusing unguarded v4->v5 self-mode migration"
           | exception Db.Error (code, json) ->
               assert_equal ~printer:string_of_int 1 code;
               let err_code = Yojson.Safe.Util.(json |> member "error" |> member "code" |> to_string) in
               let detail = Yojson.Safe.Util.(json |> member "error" |> member "facts" |> member "detail" |> to_string) in
               assert_equal ~printer:Fun.id "E_DB_ERROR" err_code;
               assert_bool "detail mentions BP3_ALLOW_SCHEMA_MIGRATE=1"
                 (Db.contains_substr ~sub:"BP3_ALLOW_SCHEMA_MIGRATE=1" detail));
          assert_equal ~printer:string_of_int 4 (Db.query_int raw "PRAGMA user_version;" []);
          Db.migrate_with ~db_path:p ~default_path:p ~bp3_db_env:None
            ~self_root:(Some "/Users/example/m/bp3") ~exe_path:dev_exe
            ~allow_migrate:true ~ephemeral_check:(fun _ -> false) raw;
          assert_equal ~printer:string_of_int 7 (Db.query_int raw "PRAGMA user_version;" [])))

let case_with_db_readonly_absent_and_existing _ =
  with_temp_dir (fun d ->
      let absent = Filename.concat (Filename.concat d "missing-dir") "bp3.sqlite" in
      let got_absent = Db.with_db_readonly ~path:absent (fun _ -> 1) in
      assert_equal None got_absent;
      assert_bool "absent DB file must not be created" (not (Sys.file_exists absent));
      assert_bool "absent parent dir must not be created"
        (not (Sys.file_exists (Filename.dirname absent)));
      let existing = Filename.concat d "ro.sqlite" in
      ignore (Db.info ~path:existing ());
      (* Make file read-only (0o444) to prove with_db_readonly issues zero write pragmas/migrations. *)
      Unix.chmod existing 0o444;
      Fun.protect
        ~finally:(fun () -> try Unix.chmod existing 0o644 with Unix.Unix_error _ -> ())
        (fun () ->
          let got_ver =
            Db.with_db_readonly ~path:existing (fun db ->
                Db.query_int db "PRAGMA user_version;" []) in
          assert_equal (Some 7) got_ver))

let case_format_utc_iso_and_epoch_int_of_iso_or_date _ =
  let expected_utc = 1797073200 in (* 2026-12-12T11:00:00Z *)
  assert_equal ~printer:Fun.id "2026-12-12T11:00:00Z" (Db.format_utc_iso expected_utc);
  assert_equal (Some (float_of_int expected_utc)) (Util.epoch_of_iso "2026-12-12T11:00:00Z");
  assert_equal None (Util.epoch_of_iso "2026-12-12T06:00:00-05:00");
  assert_equal (Some expected_utc)
    (Util.epoch_int_of_iso_or_date ~end_of_day:false "2026-12-12T06:00:00-05:00");
  assert_equal (Some expected_utc)
    (Util.epoch_int_of_iso_or_date ~end_of_day:false "2026-12-12T16:30:00+05:30");
  assert_equal (Some 1797033600)
    (Util.epoch_int_of_iso_or_date ~end_of_day:false "2026-12-12");
  assert_equal (Some 1797119999)
    (Util.epoch_int_of_iso_or_date ~end_of_day:true "2026-12-12");
  assert_equal None (Util.epoch_int_of_iso_or_date ~end_of_day:false "2026-02-29");
  assert_bool "leap day 2024-02-29 valid"
    (Util.epoch_int_of_iso_or_date ~end_of_day:false "2024-02-29" <> None);
  assert_equal None (Util.epoch_int_of_iso_or_date ~end_of_day:false "2026-12-12T06:00:00+24:00")

let case_run_argv_timeout_dual_fd_caps_and_timeout _ =
  (* 1. Dual-fd >64KB stdout AND >64KB stderr simultaneously with zero deadlock. *)
  let big_cmd =
    [ "/bin/sh"; "-c";
      "awk 'BEGIN{s=\"\"; for(i=0;i<100;i++) s=s \"0123456789\"; for(j=0;j<90;j++){ printf \"%s\", s; printf \"%s\", s > \"/dev/stderr\" }}'" ] in
  (match
     Gitx.run_argv_timeout ~stderr_mode:`Separate ~cap_mode:`Unbounded ~timeout_s:5.0 big_cmd
   with
   | `Ok (0, out, err) ->
       assert_equal ~printer:string_of_int 90000 (String.length out);
       assert_equal ~printer:string_of_int 90000 (String.length err)
   | _ -> assert_failure "expected dual-fd >64KB Ok without deadlock");
  (* 2. Truncate cap keeps prefix and drains child cleanly. *)
  let med_cmd =
    [ "/bin/sh"; "-c";
      "awk 'BEGIN{for(i=0;i<500;i++) printf \"AAAAAAAAAA\"}'" ] in
  (match
     Gitx.run_argv_timeout ~stderr_mode:`Merge ~cap_mode:(`Truncate 128) ~timeout_s:5.0 med_cmd
   with
   | `Ok (0, out, "") -> assert_equal ~printer:string_of_int 128 (String.length out)
   | _ -> assert_failure "expected Truncate 128 Ok");
  (* 3. Abort cap terminates child on overflow. *)
  (match
     Gitx.run_argv_timeout ~stderr_mode:`Discard ~cap_mode:(`Abort 128) ~timeout_s:5.0 med_cmd
   with
   | `Overflow 128 -> ()
   | _ -> assert_failure "expected Overflow 128");
  (* 4. Timeout kills hung child cleanly. *)
  match
    Gitx.run_argv_timeout ~stderr_mode:`Separate ~cap_mode:`Unbounded ~timeout_s:0.2
      [ "sleep"; "5" ]
  with
  | `Timeout -> ()
  | _ -> assert_failure "expected Timeout"

let case_split_opt_value_and_resolve_format _ =
  assert_equal (Some (Ok ("table", [ "--fast" ])))
    (Db.split_opt_value "--format" [ "--format"; "table"; "--fast" ]);
  assert_equal (Some (Ok ("json", [ "pos" ])))
    (Db.split_opt_value "--format" [ "--format=json"; "pos" ]);
  assert_equal (Some (Ok ("", [])))
    (Db.split_opt_value "--format" [ "--format=" ]);
  assert_equal (Some (Error "--format requires a value"))
    (Db.split_opt_value "--format" [ "--format" ]);
  assert_equal None
    (Db.split_opt_value "--format" [ "--other"; "x" ]);
  let allowed = [ "json"; "table"; "list" ] in
  assert_equal (Ok "table") (Db.resolve_format ~allowed ~stdout_is_tty:true None);
  assert_equal (Ok "json") (Db.resolve_format ~allowed ~stdout_is_tty:false None);
  assert_equal (Ok "json") (Db.resolve_format ~allowed ~stdout_is_tty:true (Some "json"));
  assert_equal (Ok "table") (Db.resolve_format ~allowed ~stdout_is_tty:false (Some " table "));
  assert_equal (Ok "list") (Db.resolve_format ~allowed ~stdout_is_tty:true (Some "list"));
  assert_equal (Ok "json")
    (Db.resolve_format ~default_tty:"json" ~default_pipe:"json" ~allowed:[ "json"; "table" ]
       ~stdout_is_tty:true None);
  (match Db.resolve_format ~allowed ~stdout_is_tty:false (Some "yaml") with
   | Error m -> assert_bool "mentions yaml" (Db.contains_substr ~sub:"yaml" m)
   | Ok v -> assert_failure ("expected Error for yaml, got: " ^ v));
  match Db.resolve_format ~allowed:[ "json"; "table" ] ~stdout_is_tty:true (Some "list") with
  | Error m -> assert_bool "mentions list" (Db.contains_substr ~sub:"list" m)
  | Ok v -> assert_failure ("expected Error for disallowed list, got: " ^ v)

let case_display_width_format_table_and_format_list _ =
  assert_equal ~printer:string_of_int 4 (Db.display_width "abcd");
  (* Box-drawing ─► (6 UTF-8 bytes) = 2 display cells; em-dash — (3 bytes) = 1 cell *)
  assert_equal ~printer:string_of_int 2 (Db.display_width "\xe2\x94\x80\xe2\x96\xba");
  assert_equal ~printer:string_of_int 1 (Db.display_width "\xe2\x80\x94");
  (* ANSI CSI stripped to 0 width *)
  assert_equal ~printer:string_of_int 2 (Db.display_width "\x1b[32mok\x1b[0m");
  (* East Asian wide characters = 2 cells each *)
  assert_equal ~printer:string_of_int 4 (Db.display_width "\xe4\xb8\xad\xe6\x96\x87");
  (* Table aligns UTF-8 cells by display width rather than byte length *)
  let tbl =
    Db.format_table [ "edge"; "note" ]
      [ [ "a\xe2\x94\x80\xe2\x96\xbab"; "first" ]; [ "abcd"; "second" ] ]
  in
  let expected = "edge  note\na\xe2\x94\x80\xe2\x96\xbab  first\nabcd  second\n" in
  assert_equal ~printer:Fun.id expected tbl;
  assert_equal ~printer:Fun.id "" (Db.format_list []);
  assert_equal ~printer:Fun.id "q1\nq2\n" (Db.format_list [ "q1"; "q2" ])

let law_resolve_format_tty_override_and_list_lines =
  let open QCheck2.Gen in
  let allowed = [ "json"; "table"; "list" ] in
  let fmt_opt = oneof [ return None; map (fun s -> Some s) (oneof_list allowed) ] in
  let ids_gen = list_size (int_range 0 8) (string_size ~gen:(char_range 'a' 'z') (int_range 1 6)) in
  QCheck2.Test.make ~count:200 ~name:"law_resolve_format_tty_override_and_list_lines"
    (triple bool fmt_opt ids_gen)
    (fun (is_tty, raw, ids) ->
      let fmt_ok =
        match Db.resolve_format ~allowed ~stdout_is_tty:is_tty raw, raw with
        | Ok v, Some r -> v = String.trim r
        | Ok v, None -> v = (if is_tty then "table" else "json")
        | Error _, _ -> false
      in
      let rendered = Db.format_list ids in
      let list_ok =
        if ids = [] then rendered = ""
        else
          let lines =
            String.split_on_char '\n' rendered
            |> List.filter (fun s -> s <> "")
          in
          lines = ids && String.ends_with ~suffix:"\n" rendered
      in
      fmt_ok && list_ok)

let () =
  run_test_tt_main
    ("db"
     >::: [
            "case_fresh_init_and_idempotent_reopen" >:: case_fresh_init_and_idempotent_reopen;
            "case_with_db_readonly_absent_and_existing" >:: case_with_db_readonly_absent_and_existing;
            "case_format_utc_iso_and_epoch_int_of_iso_or_date"
            >:: case_format_utc_iso_and_epoch_int_of_iso_or_date;
            "case_run_argv_timeout_dual_fd_caps_and_timeout"
            >:: case_run_argv_timeout_dual_fd_caps_and_timeout;
            "case_v1_to_v2_migration_preserves_rows_and_prunes_ephemeral"
            >:: case_v1_to_v2_migration_preserves_rows_and_prunes_ephemeral;
            "case_v2_to_v3_migration_preserves_data_and_adds_v3_tables"
            >:: case_v2_to_v3_migration_preserves_data_and_adds_v3_tables;
            "case_v3_to_v4_migration_preserves_data_and_adds_red_ink_events"
            >:: case_v3_to_v4_migration_preserves_data_and_adds_red_ink_events;
            "case_v4_to_v5_migration_preserves_data_and_enforces_deployments_checks"
            >:: case_v4_to_v5_migration_preserves_data_and_enforces_deployments_checks;
            "case_v5_to_v6_migration_and_release_acks_claim_rollback"
            >:: case_v5_to_v6_migration_and_release_acks_claim_rollback;
            "case_v6_to_v7_migration_adds_tickets_auto_land_default_zero"
            >:: case_v6_to_v7_migration_adds_tickets_auto_land_default_zero;
            "case_self_mode_schema_migration_guard" >:: case_self_mode_schema_migration_guard;
            "case_forward_schema_version_refuses_with_db_error"
            >:: case_forward_schema_version_refuses_with_db_error;
            "case_unwritable_parent_path_refuses_with_db_error"
            >:: case_unwritable_parent_path_refuses_with_db_error;
            "case_kv_config_whitelist_and_crud" >:: case_kv_config_whitelist_and_crud;
            "case_backup_check_corrupt_and_cloud_warning"
            >:: case_backup_check_corrupt_and_cloud_warning;
            "case_cli_help_never_creates_db_file" >:: case_cli_help_never_creates_db_file;
            "case_cli_info_check_config_and_usage_errors"
            >:: case_cli_info_check_config_and_usage_errors;
            "case_slugify_and_reserved_slugs" >:: case_slugify_and_reserved_slugs;
            "case_split_opt_value_and_resolve_format" >:: case_split_opt_value_and_resolve_format;
            "case_display_width_format_table_and_format_list"
            >:: case_display_width_format_table_and_format_list;
            QCheck_ounit.to_ounit2_test law_resolve_path_precedence;
            QCheck_ounit.to_ounit2_test law_daily_snapshot_pruning_safety;
            QCheck_ounit.to_ounit2_test law_resolve_format_tty_override_and_list_lines;
          ])
