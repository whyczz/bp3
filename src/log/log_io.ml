(* log_io — thin read-only SQLite v5 milestone collector and bounded-timeout
   zero-shell `git -C` collector for `bp3 log`.
   Never creates an absent BP3_DB; catches all DB/filesystem/git errors
   explicitly and degrades gracefully per repo via structured warnings[]. *)

open Gitx
open Syntax.Result_syntax

let default_git_timeout_s = 5.0

(* ---------- Error classification helpers ---------- *)

let is_busy_string s =
  let u = String.uppercase_ascii s in
  Util.contains_sub u "BUSY" || Util.contains_sub u "LOCKED"

let db_err_of_detail detail =
  if is_busy_string detail then
    cli_error "E_DB_BUSY"
      (`Assoc [ ("detail", json_str detail) ])
      ("SQLite busy: " ^ detail ^ "; retry.") 1
  else
    cli_error Names.e_db_error
      (`Assoc [ ("detail", json_str detail) ])
      ("SQLite error: " ^ detail) 1

let detail_of_db_json j =
  match j |> Util.member "error" |> Util.member "facts" |> Util.member "detail" with
  | `String s when s <> "" -> s
  | _ -> Yojson.Safe.to_string j

let dedup_preserve ~case_sensitive xs =
  let rec go seen acc = function
    | [] -> List.rev acc
    | x :: rest ->
        let k = if case_sensitive then x else String.lowercase_ascii x in
        if List.mem k seen then go seen acc rest
        else go (k :: seen) (x :: acc) rest in
  go [] [] xs

(* ---------- Per-invocation lenient quest.json title cache ---------- *)

let make_quest_meta_loader () =
  let cache : (string * string, Release.quest_meta option) Hashtbl.t = Hashtbl.create 32 in
  fun ~root ~slug ->
    match Hashtbl.find_opt cache (root, slug) with
    | Some v -> v
    | None ->
        let p =
          Filename.concat
            (Filename.concat (Filename.concat (Filename.concat root "docs") "quests") slug)
            "quest.json" in
        let meta =
          if Sys.file_exists p && not (Sys.is_directory p) then
            let raw = Gitx.read_file_or p "" in
            if String.trim raw = "" then None else Some (Release.parse_quest_json raw)
          else None in
        Hashtbl.replace cache (root, slug) meta;
        meta

let quest_title_of ~load_meta ~root ~slug =
  match load_meta ~root ~slug with
  | Some (m : Release.quest_meta) when String.trim m.title <> "" -> String.trim m.title
  | _ -> slug

(* ---------- Read-only SQLite v5 milestone collector ---------- *)

type sqlite_snapshot = {
  ss_repos : Repo_store.repo list;
  ss_events : Log.event list;
  ss_release_quest : (string * string, string) Hashtbl.t;
  ss_commit_quest : (string * string, string) Hashtbl.t;
}

let parse_ts_opt raw =
  Util.epoch_int_of_iso_or_date ~end_of_day:false (String.trim raw)

let select_repos ~requested (all : Repo_store.repo list) : (Repo_store.repo list, cli_err) result =
  match requested with
  | [] -> Ok all
  | names ->
      let uniq = dedup_preserve ~case_sensitive:true names in
      let rec resolve acc = function
        | [] ->
            Ok
              (List.sort
                 (fun (a : Repo_store.repo) (b : Repo_store.repo) -> String.compare a.name b.name)
                 acc)
        | name :: rest -> (
            match List.find_opt (fun (r : Repo_store.repo) -> r.name = name) all with
            | Some r -> resolve (r :: acc) rest
            | None -> cli_not_found "repo" name) in
      resolve [] uniq

let collect_sqlite_in ~load_meta ~(query : Log.query) db : (sqlite_snapshot, cli_err) result =
  let ver = Db.query_int db "PRAGMA user_version;" [] in
  if ver < 5 then
    cli_error Names.e_db_error
      (`Assoc [ ("schema_version", `Int ver); ("required", `Int 5) ])
      (Printf.sprintf
         "bp3.sqlite schema v%d is older than v5; run `bp3 db check` to migrate first." ver)
      1
  else
    let all_repos = Repo_store.list_in db in
    let* repos = select_repos ~requested:query.repos all_repos in
    let repo_by_id : (int, Repo_store.repo) Hashtbl.t = Hashtbl.create 16 in
    let repo_by_name : (string, Repo_store.repo) Hashtbl.t = Hashtbl.create 16 in
    List.iter
      (fun (r : Repo_store.repo) ->
        Hashtbl.replace repo_by_id r.repo_id r;
        Hashtbl.replace repo_by_name r.name r)
      repos;
    let rel_map : (string * string, string) Hashtbl.t = Hashtbl.create 32 in
    let sha_map : (string * string, string) Hashtbl.t = Hashtbl.create 64 in
    (* 1. quests -> started + landed + release_tag map *)
    let quest_events =
      Db.query_rows db
        "SELECT repo_id, slug, map_slug, status, started_at, landed_at, release_tag FROM quests;"
        []
      |> List.concat_map (fun row ->
             let rid = Db.data_to_int row.(0) in
             match Hashtbl.find_opt repo_by_id rid with
             | None -> []
             | Some r ->
                 let slug = Db.data_to_str row.(1) in
                 let map_slug = Db.data_to_str_opt row.(2) in
                 let status = Db.data_to_str row.(3) in
                 let started_at = Db.data_to_str row.(4) in
                 let landed_at = Db.data_to_str_opt row.(5) in
                 let release_tag = Db.data_to_str_opt row.(6) in
                 (match release_tag with
                  | Some t when String.trim t <> "" ->
                      Hashtbl.replace rel_map (r.name, String.trim t) slug
                  | _ -> ());
                 let title = quest_title_of ~load_meta ~root:r.root_path ~slug in
                 let ev_started =
                   match parse_ts_opt started_at with
                   | None -> []
                   | Some ts_s ->
                       [
                         {
                           Log.ev_id = Printf.sprintf "bp3:quest:%s:%s:started" r.name slug;
                           ev_ts = Db.format_utc_iso ts_s;
                           ev_ts_s = ts_s;
                           ev_repo = r.name;
                           ev_kind = Log.Quest;
                           ev_ref = slug;
                           ev_title = title;
                           ev_meta =
                             [
                               ("event", `String "started");
                               ("status", `String status);
                               ("map_slug", Log.opt_str_json map_slug);
                             ];
                         };
                       ] in
                 let ev_landed =
                   match Option.bind landed_at parse_ts_opt with
                   | None -> []
                   | Some ts_s ->
                       [
                         {
                           Log.ev_id = Printf.sprintf "bp3:quest:%s:%s:landed" r.name slug;
                           ev_ts = Db.format_utc_iso ts_s;
                           ev_ts_s = ts_s;
                           ev_repo = r.name;
                           ev_kind = Log.Quest;
                           ev_ref = slug;
                           ev_title = title;
                           ev_meta =
                             [
                               ("event", `String "landed");
                               ("release_tag", Log.opt_str_json release_tag);
                               ("map_slug", Log.opt_str_json map_slug);
                             ];
                         };
                       ] in
                 ev_started @ ev_landed) in
    (* 2. ledger_events -> commit_sha -> quest map + quest canceled *)
    Db.query_rows db
      "SELECT repo_id, quest, commit_sha FROM ledger_events \
       WHERE commit_sha IS NOT NULL AND commit_sha <> '';"
      []
    |> List.iter (fun row ->
           let rid = Db.data_to_int row.(0) in
           match Hashtbl.find_opt repo_by_id rid with
           | None -> ()
           | Some r ->
               let qslug = Db.data_to_str row.(1) in
               let sha = String.trim (Db.data_to_str row.(2)) in
               if sha <> "" && qslug <> "" then
                 Hashtbl.replace sha_map (r.name, sha) qslug);
    let canceled_events =
      Db.query_rows db
        "SELECT repo_id, quest, ts, reason FROM ledger_events \
         WHERE node = '' AND edge = 'delete';"
        []
      |> List.filter_map (fun row ->
             let rid = Db.data_to_int row.(0) in
             match Hashtbl.find_opt repo_by_id rid with
             | None -> None
             | Some r -> (
                 let slug = Db.data_to_str row.(1) in
                 let ts_raw = Db.data_to_str row.(2) in
                 let reason = Db.data_to_str row.(3) in
                 match parse_ts_opt ts_raw with
                 | None -> None
                 | Some ts_s ->
                     let title = quest_title_of ~load_meta ~root:r.root_path ~slug in
                     Some
                       {
                         Log.ev_id = Printf.sprintf "bp3:quest:%s:%s:canceled" r.name slug;
                         ev_ts = Db.format_utc_iso ts_s;
                         ev_ts_s = ts_s;
                         ev_repo = r.name;
                         ev_kind = Log.Quest;
                         ev_ref = slug;
                         ev_title = title;
                         ev_meta =
                           [
                             ("event", `String "canceled");
                             ("reason", `String reason);
                           ];
                       })) in
    (* 3. red_ink_events (boundary kinds only -> past-tense meta.event) *)
    let red_ink_events =
      Db.query_rows db
        "SELECT repo_id, target_kind, target_slug, seq, kind, slice, ts \
         FROM red_ink_events WHERE kind IN ('start', 'finish', 'cancel');"
        []
      |> List.filter_map (fun row ->
             let rid = Db.data_to_int row.(0) in
             match Hashtbl.find_opt repo_by_id rid with
             | None -> None
             | Some r -> (
                 let target_kind = Db.data_to_str row.(1) in
                 let slug = Db.data_to_str row.(2) in
                 let seq = Db.data_to_int row.(3) in
                 let raw_kind = Db.data_to_str row.(4) in
                 let slice = Db.data_to_str row.(5) in
                 let ts_raw = Db.data_to_str row.(6) in
                 match (Log.normalize_red_ink_event raw_kind, parse_ts_opt ts_raw) with
                 | Some ev_name, Some ts_s ->
                     Some
                       {
                         Log.ev_id =
                           Printf.sprintf "bp3:red_ink:%s:%s:%s:%d" r.name target_kind slug seq;
                         ev_ts = Db.format_utc_iso ts_s;
                         ev_ts_s = ts_s;
                         ev_repo = r.name;
                         ev_kind = Log.Red_ink;
                         ev_ref = slug;
                         ev_title = Printf.sprintf "%s %s (%s)" target_kind slug ev_name;
                         ev_meta =
                           [
                             ("event", `String ev_name);
                             ("target_kind", `String target_kind);
                             ("slice", `String slice);
                             ("seq", `Int seq);
                           ];
                       }
                 | _ -> None)) in
    (* 4. map_events (boundary edges only -> past-tense meta.event) *)
    let map_events =
      Db.query_rows db
        "SELECT id, repo_id, map_slug, ts, edge, wave, reason \
         FROM map_events WHERE edge IN ('start', 'wave_pass', 'promote', 'cancel');"
        []
      |> List.filter_map (fun row ->
             let id = Db.data_to_int row.(0) in
             let rid = Db.data_to_int row.(1) in
             match Hashtbl.find_opt repo_by_id rid with
             | None -> None
             | Some r -> (
                 let map_slug = Db.data_to_str row.(2) in
                 let ts_raw = Db.data_to_str row.(3) in
                 let raw_edge = Db.data_to_str row.(4) in
                 let wave = Db.data_to_int_opt row.(5) in
                 let reason = Db.data_to_str row.(6) in
                 match (Log.normalize_map_event raw_edge, parse_ts_opt ts_raw) with
                 | Some ev_name, Some ts_s ->
                     let title =
                       match wave with
                       | Some w -> Printf.sprintf "%s (%s wave %d)" map_slug ev_name w
                       | None -> Printf.sprintf "%s (%s)" map_slug ev_name in
                     Some
                       {
                         Log.ev_id = Printf.sprintf "bp3:map:%s:%s:%d" r.name map_slug id;
                         ev_ts = Db.format_utc_iso ts_s;
                         ev_ts_s = ts_s;
                         ev_repo = r.name;
                         ev_kind = Log.Map;
                         ev_ref = map_slug;
                         ev_title = title;
                         ev_meta =
                           [
                             ("event", `String ev_name);
                             ("wave", Log.opt_int_json wave);
                             ("reason", `String reason);
                           ];
                       }
                 | _ -> None)) in
    (* 5. deployments *)
    let deploy_events =
      Db.query_rows db
        "SELECT id, repo_id, target, kind, ref_tag, commit_sha, status, exit_code, created_at \
         FROM deployments;"
        []
      |> List.filter_map (fun row ->
             let id = Db.data_to_int row.(0) in
             let rid = Db.data_to_int row.(1) in
             match Hashtbl.find_opt repo_by_id rid with
             | None -> None
             | Some r -> (
                 let target = Db.data_to_str row.(2) in
                 let deploy_kind = Db.data_to_str row.(3) in
                 let ref_tag = Db.data_to_str_opt row.(4) in
                 let commit_sha = Db.data_to_str_opt row.(5) in
                 let status = Db.data_to_str row.(6) in
                 let exit_code = Db.data_to_int row.(7) in
                 let created_at = Db.data_to_str row.(8) in
                 match parse_ts_opt created_at with
                 | None -> None
                 | Some ts_s ->
                     let tag_part =
                       match ref_tag with Some t when t <> "" -> " (" ^ t ^ ")" | _ -> "" in
                     Some
                       {
                         Log.ev_id = Printf.sprintf "bp3:deploy:%s:%s:%d" r.name target id;
                         ev_ts = Db.format_utc_iso ts_s;
                         ev_ts_s = ts_s;
                         ev_repo = r.name;
                         ev_kind = Log.Deploy;
                         ev_ref = target;
                         ev_title =
                           Printf.sprintf "%s %s -> %s%s" deploy_kind target status tag_part;
                         ev_meta =
                           [
                             ("target", `String target);
                             ("deploy_kind", `String deploy_kind);
                             ("status", `String status);
                             ("ref_tag", Log.opt_str_json ref_tag);
                             ("commit_sha", Log.opt_str_json commit_sha);
                             ("exit_code", `Int exit_code);
                           ];
                       })) in
    (* 6. tickets (resolved only, strictly scoped to selected repos[] by to_repo) *)
    let ticket_events =
      Db.query_rows db
        "SELECT id, from_repo, to_repo, kind, title, status, resolved_at \
         FROM tickets \
         WHERE status IN ('done', 'dismissed') AND resolved_at IS NOT NULL AND resolved_at <> '';"
        []
      |> List.filter_map (fun row ->
             let id = Db.data_to_int row.(0) in
             let from_repo = Db.data_to_str row.(1) in
             let to_repo = Db.data_to_str row.(2) in
             if not (Hashtbl.mem repo_by_name to_repo) then None
             else
               let tkind = Db.data_to_str row.(3) in
               let title = Db.data_to_str row.(4) in
               let status = Db.data_to_str row.(5) in
               let resolved_at = Db.data_to_str row.(6) in
               match parse_ts_opt resolved_at with
               | None -> None
               | Some ts_s ->
                   Some
                     {
                       Log.ev_id = Printf.sprintf "bp3:ticket:%d:%s" id status;
                       ev_ts = Db.format_utc_iso ts_s;
                       ev_ts_s = ts_s;
                       ev_repo = to_repo;
                       ev_kind = Log.Ticket;
                       ev_ref = Printf.sprintf "#%d" id;
                       ev_title = title;
                       ev_meta =
                         [
                           ("event", `String status);
                           ("ticket_id", `Int id);
                           ("ticket_kind", `String tkind);
                           ("from_repo", `String from_repo);
                           ("status", `String status);
                         ];
                     }) in
    Ok
      {
        ss_repos = repos;
        ss_events =
          quest_events @ canceled_events @ red_ink_events @ map_events @ deploy_events
          @ ticket_events;
        ss_release_quest = rel_map;
        ss_commit_quest = sha_map;
      }

(* ---------- Bounded zero-shell read-only git collectors ---------- *)

let run_git ~git_env ~timeout_s ~root args =
  Gitx.run_argv_timeout
    ~overrides:(("GIT_TERMINAL_PROMPT", "0") :: git_env)
    ~stderr_mode:`Separate
    ~cap_mode:`Unbounded
    ~timeout_s
    ("git" :: "-C" :: root :: args)

let warn_of_git_outcome ~repo ~root ~label = function
  | `Timeout ->
      {
        Log.w_code = "W_GIT_TIMEOUT";
        w_repo = Some repo;
        w_root = Some root;
        w_detail = Printf.sprintf "git %s timed out" label;
      }
  | `Overflow n ->
      {
        Log.w_code = "W_GIT_ERROR";
        w_repo = Some repo;
        w_root = Some root;
        w_detail = Printf.sprintf "git %s exceeded %d bytes" label n;
      }
  | `Io_err m ->
      {
        Log.w_code = "W_GIT_ERROR";
        w_repo = Some repo;
        w_root = Some root;
        w_detail = Printf.sprintf "git %s I/O error: %s" label m;
      }
  | `Spawn_error m ->
      {
        Log.w_code = "W_GIT_ERROR";
        w_repo = Some repo;
        w_root = Some root;
        w_detail = Printf.sprintf "git %s spawn failed: %s" label m;
      }
  | `Signaled s ->
      {
        Log.w_code = "W_GIT_ERROR";
        w_repo = Some repo;
        w_root = Some root;
        w_detail = Printf.sprintf "git %s killed by signal %d" label s;
      }
  | `Stopped s ->
      {
        Log.w_code = "W_GIT_ERROR";
        w_repo = Some repo;
        w_root = Some root;
        w_detail = Printf.sprintf "git %s stopped by signal %d" label s;
      }
  | `Ok (code, _out, err) ->
      {
        Log.w_code = "W_GIT_ERROR";
        w_repo = Some repo;
        w_root = Some root;
        w_detail =
          Printf.sprintf "git %s exited %d%s" label code
            (let e = String.trim err in
             if e = "" then "" else ": " ^ e);
      }

let is_git_dir ~root = Git_discover.is_git_dir root

let has_any_local_commit ~root =
  match Git_discover.discover root with
  | Some info -> Git_discover.has_local_branch info
  | None -> false

(* Deterministic --branches default precedence:
   origin/HEAD local target -> master -> main -> HEAD. Zero git forks. *)
let resolve_default_branch_ref ~root =
  match Git_discover.discover root with
  | None -> "HEAD"
  | Some info ->
      let origin_candidate =
        match Git_discover.read_symref info "refs/remotes/origin/HEAD" with
        | Some target -> (
            match Util.strip_prefix ~prefix:"refs/remotes/origin/" target with
            | Some b when b <> "" && Git_discover.resolve_branch info b <> None ->
                Some ("refs/heads/" ^ b)
            | _ -> None)
        | None -> None
      in
      match origin_candidate with
      | Some r -> r
      | None ->
          if Git_discover.resolve_branch info "master" <> None then "refs/heads/master"
          else if Git_discover.resolve_branch info "main" <> None then "refs/heads/main"
          else "HEAD"

let parse_git_config_regexp raw =
  let email, name =
    String.split_on_char '\n' raw
    |> List.fold_left
         (fun (em, nm) line ->
           let s = String.trim line in
           if s = "" then (em, nm)
           else
             match String.index_opt s ' ' with
             | None -> (em, nm)
             | Some sp ->
                 let key = String.lowercase_ascii (String.sub s 0 sp) in
                 let v = String.trim (String.sub s (sp + 1) (String.length s - sp - 1)) in
                 if v = "" then (em, nm)
                 else if key = "user.email" then (Some v, nm)
                 else if key = "user.name" then (em, Some v)
                 else (em, nm))
         (None, None)
  in
  (match email with Some e -> [ e ] | None -> [])
  @ (match name with Some n -> [ n ] | None -> [])

let resolve_repo_author_filter ~git_env ~timeout_s ~(repo : Repo_store.repo) ~(query : Log.query)
  : Log.author_filter * string list * Log.warning list =
  if (not query.mine) && query.authors = [] then (Log.Unfiltered, [], [])
  else
    let mine_ids =
      if not query.mine then []
      else
        match
          run_git ~git_env ~timeout_s ~root:repo.root_path
            [ "config"; "--get-regexp"; "^user\\.(email|name)$" ]
        with
        | `Ok (0, out, _) -> parse_git_config_regexp out
        | _ -> [] in
    let combined = dedup_preserve ~case_sensitive:false (mine_ids @ query.authors) in
    if query.mine && combined = [] then
      let w =
        {
          Log.w_code = "W_IDENTITY_UNSET";
          w_repo = Some repo.name;
          w_root = Some repo.root_path;
          w_detail =
            "--mine requested but neither git config user.email nor user.name is set; failing closed (0 commits matched)";
        } in
      (Log.Match [], [], [ w ])
    else (Log.Match combined, combined, [])

let scan_repo ~load_meta ~git_env ~timeout_s ~(query : Log.query) (repo : Repo_store.repo)
  : Log.repo_scan * Log.repo_git_data option * Log.warning list =
  let root = repo.root_path in
  if not (is_git_dir ~root) then
    let scan =
      {
        Log.rs_name = repo.name;
        rs_root = root;
        rs_mode = repo.mode;
        rs_scanned = false;
        rs_author_filter = [];
      } in
    let w =
      {
        Log.w_code = "W_REPO_UNAVAILABLE";
        w_repo = Some repo.name;
        w_root = Some root;
        w_detail = "registered repository path is missing, unreadable, or not a git repository";
      } in
    (scan, None, [ w ])
  else
    let af, af_list, id_warns =
      if Log.wants_kind query Log.Commit then
        resolve_repo_author_filter ~git_env ~timeout_s ~repo ~query
      else (Log.Unfiltered, [], []) in
    let tags, tag_warns =
      if not (Log.wants_kind query Log.Release) then ([], [])
      else
        match
          run_git ~git_env ~timeout_s ~root
            [
              "for-each-ref";
              "--sort=creatordate";
              "--format=%1e%(refname:short)%00%(creatordate:unix)%00%(objectname:short)%00%(contents:subject)%00%(contents)";
              "refs/tags";
            ]
        with
        | `Ok (0, out, _) -> (Log.parse_for_each_ref out, [])
        | other -> ([], [ warn_of_git_outcome ~repo:repo.name ~root ~label:"for-each-ref" other ]) in
    let any_commits =
      if Log.wants_kind query Log.Quest || Log.wants_kind query Log.Commit then
        has_any_local_commit ~root
      else false in
    let scoped, scoped_warns =
      if (not (Log.wants_kind query Log.Quest)) || not any_commits then ([], [])
      else
        match
          run_git ~git_env ~timeout_s ~root
            [
              "log";
              "--branches";
              "--diff-filter=A";
              "--format=format:%x1e%H%x00%at";
              "--name-only";
              "--";
              "docs/quests/*/quest.json";
            ]
        with
        | `Ok (0, out, _) ->
            let items =
              Log.parse_scoped_quests_log out
              |> List.map (fun (slug, ts_s, sha) ->
                     let meta = load_meta ~root ~slug in
                     let title =
                       Option.bind meta (fun (m : Release.quest_meta) ->
                           let t = String.trim m.title in
                           if t = "" then None else Some t) in
                     let status = Option.bind meta (fun (m : Release.quest_meta) -> m.status) in
                     {
                       Log.rq_slug = slug;
                       rq_ts_s = ts_s;
                       rq_commit_sha = sha;
                       rq_title = title;
                       rq_status = status;
                     }) in
            (items, [])
        | other ->
            ([], [ warn_of_git_outcome ~repo:repo.name ~root ~label:"log (scoped quests)" other ]) in
    let commits, commit_warns =
      if (not (Log.wants_kind query Log.Commit)) || not any_commits then ([], [])
      else
        let ref_args =
          match query.branches with
          | Log.All_local -> [ "--branches" ]
          | Log.Default_only -> [ resolve_default_branch_ref ~root ] in
        match
          run_git ~git_env ~timeout_s ~root
            ("log"
             :: ref_args
             @ [
                 "--no-merges";
                 "--use-mailmap";
                 "--format=format:%x1e%H%x00%at%x00%ct%x00%ae%x00%an%x00%s%x00%D";
                 "--numstat";
               ])
        with
        | `Ok (0, out, _) -> (Log.parse_git_log_numstat out, [])
        | other ->
            ([], [ warn_of_git_outcome ~repo:repo.name ~root ~label:"log (commits)" other ]) in
    let scan =
      {
        Log.rs_name = repo.name;
        rs_root = root;
        rs_mode = repo.mode;
        rs_scanned = true;
        rs_author_filter = af_list;
      } in
    let git_data =
      {
        Log.rg_repo = repo.name;
        rg_author_filter = af;
        rg_tags = tags;
        rg_scoped = scoped;
        rg_commits = commits;
      } in
    (scan, Some git_data, id_warns @ tag_warns @ scoped_warns @ commit_warns)

(* ---------- Public entry point ---------- *)

let run
    ?db_path
    ?now_s
    ?(git_env = [])
    ?(timeout_s = default_git_timeout_s)
    (query : Log.query) : (Log.report, cli_err) result =
  ignore now_s;
  let path = Option.value db_path ~default:(Db.resolve_path ()) in
  let load_meta = make_quest_meta_loader () in
  let snapshot_res =
    try
      match Db.with_db_readonly ~path (collect_sqlite_in ~load_meta ~query) with
      | None -> Ok None
      | Some (Ok snap) -> Ok (Some snap)
      | Some (Error e) -> Error e
    with
    | Db.Error (_, j) -> db_err_of_detail (detail_of_db_json j)
    | Sqlite3.Error m -> db_err_of_detail m
    | Sys_error m -> db_err_of_detail m
    | Unix.Unix_error (e, fn, _) ->
        db_err_of_detail (Printf.sprintf "%s: %s" fn (Unix.error_message e)) in
  let* snap_opt = snapshot_res in
  match snap_opt with
  | None ->
      let w =
        {
          Log.w_code = "W_DB_ABSENT";
          w_repo = None;
          w_root = Some path;
          w_detail = "bp3.sqlite does not exist; returning empty log without creating DB";
        } in
      Ok
        {
          Log.rep_window = query.window;
          rep_repos = [];
          rep_events = [];
          rep_truncated = false;
          rep_warnings = [ w ];
        }
  | Some snap ->
      let scanned_triples =
        List.map (scan_repo ~load_meta ~git_env ~timeout_s ~query) snap.ss_repos in
      let scans = List.map (fun (s, _, _) -> s) scanned_triples in
      let git_by_repo = List.filter_map (fun (_, g, _) -> g) scanned_triples in
      let warnings = List.concat_map (fun (_, _, ws) -> ws) scanned_triples in
      Ok
        (Log.link_and_assemble ~query ~repos:scans
           ~sqlite_events:snap.ss_events
           ~release_quest_map:snap.ss_release_quest
           ~commit_quest_map:snap.ss_commit_quest
           ~git_by_repo ~warnings)
