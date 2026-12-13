(* Warden read-only I/O edge (warden-v0 cli.1): gathers Layer-1 git/repo
   facts (active quest.json statuses, real quests, node ledgers & metrics,
   open desks, post-land commits) and Layer-2 joined Tx session traces via
   Metrics_io. Never writes git refs, state files, or .git/bp3/ records. *)
open Gitx

(* ---------- quest.json status & quest discovery ---------- *)

let quest_json_path q =
  Filename.concat (Filename.concat (Filename.concat (current_root ()) Layout.quests_root) q) Layout.quest_json_file

let feedback_json_path q =
  Filename.concat (Filename.concat (Filename.concat (current_root ()) Layout.quests_root) q) Layout.feedback_json_file

let read_opt path =
  if Sys.file_exists path && not (Sys.is_directory path) then
    let s = read_file_or path "" in
    if s = "" then None else Some s
  else None

let quest_dirs () =
  let dir = Filename.concat (current_root ()) Layout.quests_root in
  if not (Sys.file_exists dir && Sys.is_directory dir) then []
  else
    Sys.readdir dir |> Array.to_list
    |> List.filter (fun q ->
           let sub = Filename.concat dir q in
           (try Sys.is_directory sub with Sys_error _ -> false)
           && Sys.file_exists (Filename.concat sub Layout.quest_json_file))
    |> List.sort String.compare

let quest_status_on_disk q =
  Quest_spec.resolve_status_json (read_opt (quest_json_path q))

let active_quests () = Store.list_active_quests ()

let has_feedback q =
  Sys.file_exists (feedback_json_path q)

let has_quest_spec q =
  Sys.file_exists (quest_json_path q)

(* Select real quests (those with docs/quests/<q>/quest.json AND bp3 state):
   newest first by quest slug, skipping quests with feedback.json unless ~all. *)
let select_real_quests ~last ~all =
  let real =
    quest_dirs ()
    |> List.filter (fun q -> Store.fold_quest q <> None)
    |> List.sort (fun a b -> String.compare b a) in
  let filtered =
    if all then real
    else List.filter (fun q -> not (has_feedback q)) real in
  let rec take n = function
    | [] -> []
    | _ when n <= 0 -> []
    | x :: xs -> x :: take (n - 1) xs in
  let picked = if all then filtered else take last filtered in
  List.rev picked

(* ---------- desks (read-only via Worktree.load_records) ---------- *)

let open_desks_for q =
  Worktree.load_records ()
  |> List.filter (fun (r : Worktree.record) -> r.r_quest = q)
  |> List.map (fun (r : Worktree.record) ->
         let missing = not (Sys.file_exists (Worktree.abs_path r.r_path)) in
         { Warden.di_run_id = r.r_run; di_quest = r.r_quest; di_node = r.r_node;
           di_path = r.r_path; di_missing = missing })

(* ---------- post-land bugfix commits ---------- *)

let is_quest_json_rel path =
  let root_prefix = Layout.quests_root ^ "/" in
  if not (String.starts_with ~prefix:root_prefix path) then false
  else
    let rest = String.sub path (String.length root_prefix) (String.length path - String.length root_prefix) in
    match String.index_opt rest '/' with
    | None -> false
    | Some i ->
        let rel = String.sub rest (i + 1) (String.length rest - i - 1) in
        rel = Layout.quest_json_file

let is_status_only_path q path =
  let root_prefix = Layout.quests_root ^ "/" in
  if not (String.starts_with ~prefix:root_prefix path) then false
  else
    let rest = String.sub path (String.length root_prefix) (String.length path - String.length root_prefix) in
    match String.index_opt rest '/' with
    | None -> false
    | Some i ->
        let slug = String.sub rest 0 i in
        let rel = String.sub rest (i + 1) (String.length rest - i - 1) in
        rel = Layout.log_json_file (* historical log.json commits stay harmless *)
        || rel = Layout.feedback_json_file
        || (slug = q && (String.starts_with ~prefix:"demo/" rel
                         || String.starts_with ~prefix:"trial/" rel))

let parse_numstat_entries out =
  let strip_cr s =
    let n = String.length s in
    if n > 0 && s.[n - 1] = '\r' then String.sub s 0 (n - 1) else s in
  let lines =
    String.split_on_char '\n' out
    |> List.map strip_cr
    |> List.filter (fun l -> l <> "") in
  let rec loop acc = function
    | [] -> Some (List.rev acc)
    | line :: rest ->
        (match String.index_opt line '\t' with
         | None -> None
         | Some i1 ->
             (match String.index_from_opt line (i1 + 1) '\t' with
              | None -> None
              | Some i2 ->
                  let a_s = String.sub line 0 i1 in
                  let d_s = String.sub line (i1 + 1) (i2 - i1 - 1) in
                  let path = String.sub line (i2 + 1) (String.length line - i2 - 1) in
                  if path = "" then None
                  else if a_s = "-" && d_s = "-" then
                    loop ((path, None) :: acc) rest
                  else
                    (match int_of_string_opt a_s, int_of_string_opt d_s with
                     | Some a, Some d when a >= 0 && d >= 0 ->
                         loop ((path, Some (a, d)) :: acc) rest
                     | _ -> None))) in
  loop [] lines

let is_release_subject subj =
  String.starts_with ~prefix:"chore(release): v" subj
  || String.starts_with ~prefix:"chore(promote): " subj

let is_release_only_path q path =
  is_status_only_path q path
  || is_quest_json_rel path
  || path = "src/quest/gitx.ml"
  || path = "VERSION"

let file_is_status_only_at ~q ~sha:_ path =
  is_status_only_path q path

(* Single git diff-tree --numstat --no-renames call per post-land commit:
   - None => exempt status-only or release-only commit
   - Some None => git failure, malformed numstat, or empty diff (fail closed to Major)
   - Some (Some entries) => non-exempt commit with per-file numstat entries *)
let inspect_post_land_commit ~q ~sha ~subj =
  let out, code = git_out [ "diff-tree"; "--no-commit-id"; "--numstat"; "--no-renames"; "-r"; sha ] in
  if code <> 0 then Some None
  else
    match parse_numstat_entries out with
    | None -> Some None
    | Some [] -> Some None
    | Some entries ->
        let files = List.map fst entries in
        let exempt =
          List.for_all (file_is_status_only_at ~q ~sha) files
          || (is_release_subject subj && List.for_all (is_release_only_path q) files) in
        if exempt then None
        else Some (Some entries)

let last_land_commit (nodes : Warden.node_evidence list) =
  let all_terminal = nodes <> [] && List.for_all (fun (ne : Warden.node_evidence) ->
      ne.ne_state = "landed" || ne.ne_state = "deleted") nodes in
  if not all_terminal then None
  else
    let best = ref ("", "") in
    List.iter (fun (ne : Warden.node_evidence) ->
        if ne.ne_state = "landed" then
          let last_c = ref "" in
          List.iter (fun (e : Warden.ledger_entry) ->
              if not e.le_refused then begin
                (match e.le_commit with Some c when c <> "" -> last_c := c | _ -> ());
                if (e.le_edge = "land" || e.le_to = "landed") && !last_c <> "" && e.le_ts >= fst !best then
                  best := (e.le_ts, !last_c)
              end) ne.ne_entries) nodes;
    let sha = snd !best in
    if sha = "" then None else resolve_commit sha

let is_ancestor anc desc =
  run_status (git [ "merge-base"; "--is-ancestor"; anc; desc ]) = 0

(* Find the commit on HEAD that flipped docs/quests/<q>/quest.json
   to status: landed, after last_land_sha (if any). *)
let landed_status_commit q last_sha =
  let qjpath = Layout.quests_root ^ "/" ^ q ^ "/" ^ Layout.quest_json_file in
  let out, code = git_out [ "log"; "--format=%H"; "--reverse"; last_sha ^ "..HEAD"; "--"; qjpath ] in
  if code <> 0 || String.trim out = "" then None
  else
    String.split_on_char '\n' out
    |> List.map String.trim
    |> List.filter (fun s -> s <> "")
    |> List.find_opt (fun sha ->
           Quest_spec.resolve_status_json (git_show sha qjpath) = Some "landed")

let post_land_commits_for q nodes =
  match last_land_commit nodes with
  | None -> []
  | Some last_sha ->
      let work_ref = "refs/heads/" ^ Layout.work_branch q in
      let end_ref =
        match ref_tip work_ref with
        | Some tip when is_ancestor last_sha tip -> Some tip
        | _ ->
            if is_ancestor last_sha "HEAD" then
              match landed_status_commit q last_sha with
              | Some landed_sha -> Some landed_sha
              | None ->
                  let sqlite_terminal =
                    match Store.fold_quest q with
                    | Some (qrow, qs, _, _, _) ->
                        qrow.Store_db.q_status = "landed"
                        || qrow.Store_db.q_status = "canceled"
                        || qs.Store.st = "deleted"
                    | None -> false in
                  if sqlite_terminal then None
                  else
                    (match quest_status_on_disk q with
                     | Some ("landed" | "canceled") -> None
                     | _ -> Some "HEAD")
            else None in
      match end_ref with
      | None -> []
      | Some er ->
          let out, code = git_out [ "log"; "--no-merges"; "--format=%H\t%ct\t%s"; last_sha ^ ".." ^ er ] in
          if code <> 0 || String.trim out = "" then []
          else
            String.split_on_char '\n' out
            |> List.filter_map (fun raw_ln ->
                   let n = String.length raw_ln in
                   let ln =
                     if n > 0 && raw_ln.[n - 1] = '\r' then String.sub raw_ln 0 (n - 1)
                     else raw_ln in
                   if ln = "" then None
                   else match String.index_opt ln '\t' with
                     | None -> None
                     | Some i1 ->
                         let sha = String.sub ln 0 i1 in
                         (match String.index_from_opt ln (i1 + 1) '\t' with
                          | None -> None
                          | Some i2 ->
                              let ct_s = String.sub ln (i1 + 1) (i2 - i1 - 1) in
                              let subj = String.sub ln (i2 + 1) (String.length ln - i2 - 1) in
                              match inspect_post_land_commit ~q ~sha ~subj with
                              | None -> None
                              | Some plc_files ->
                                  Some { Warden.plc_sha = sha; plc_subject = subj;
                                         plc_ts = float_of_string_opt ct_s; plc_files }))

(* ---------- full-session discovery, human-log & query (warden-planned-gates session.2) ---------- *)

type session_file = {
  sf_sid : string;
  sf_harness : string;
  sf_path : string;
  sf_mtime : float;
}

let file_mtime p = try (Unix.stat p).Unix.st_mtime with Unix.Unix_error _ -> 0.

let stem_of_jsonl path =
  let b = Filename.basename path in
  if Filename.check_suffix b ".jsonl" then Filename.chop_suffix b ".jsonl" else b

let pi_sid_of_path path =
  let b = stem_of_jsonl path in
  match String.index_opt b '_' with
  | Some i when i + 1 < String.length b -> String.sub b (i + 1) (String.length b - i - 1)
  | _ -> b

let list_all_session_files_in ~ds ~pds ~ads =
  let (agy_pairs, w_agy) =
    Metrics_io.collect_dir_files Metrics_io.agy_files ads in
  let agy =
    List.map (fun (conv, p) ->
        { sf_sid = conv; sf_harness = "agy"; sf_path = p; sf_mtime = file_mtime p })
      agy_pairs in
  let (claude_paths, w_cl) =
    Metrics_io.collect_dir_files Metrics_io.main_files ds in
  let claude =
    List.map (fun p ->
        { sf_sid = stem_of_jsonl p; sf_harness = "claude"; sf_path = p; sf_mtime = file_mtime p })
      claude_paths in
  let (pi_paths, w_pi) =
    Metrics_io.collect_dir_files Metrics_io.pi_files pds in
  let pi =
    List.map (fun p ->
        { sf_sid = pi_sid_of_path p; sf_harness = "pi"; sf_path = p; sf_mtime = file_mtime p })
      pi_paths in
  let seen = Hashtbl.create 32 in
  let files =
    List.filter (fun sf ->
        let k = (sf.sf_harness, sf.sf_sid) in
        if Hashtbl.mem seen k then false else (Hashtbl.replace seen k (); true))
      (agy @ claude @ pi) in
  (files, Metrics_io.dedup_warnings (w_agy @ w_cl @ w_pi))

let list_all_session_files ~dirs ~pi_dirs ~agy_dirs =
  let (ds, pds, ads, dir_ws) = Metrics_io.resolve_dirs ~dirs ~pi_dirs ~agy_dirs in
  let (files, scan_ws) = list_all_session_files_in ~ds ~pds ~ads in
  (files, Metrics_io.dedup_warnings (dir_ws @ scan_ws))

let pick_session_file ~sid files =
  if sid = "latest" then
    List.fold_left (fun best sf ->
        match best with
        | None -> Some sf
        | Some b ->
            if sf.sf_mtime > b.sf_mtime
               || (sf.sf_mtime = b.sf_mtime && String.compare sf.sf_sid b.sf_sid > 0)
            then Some sf else Some b) None files
  else
    List.find_opt (fun sf -> sf.sf_sid = sid || stem_of_jsonl sf.sf_path = sid) files

let find_session_file_in ~sid ~ds ~pds ~ads =
  let (files, ws) = list_all_session_files_in ~ds ~pds ~ads in
  (pick_session_file ~sid files, ws)

let find_session_file ~sid ~dirs ~pi_dirs ~agy_dirs =
  let (files, ws) = list_all_session_files ~dirs ~pi_dirs ~agy_dirs in
  (pick_session_file ~sid files, ws)

let read_full_text_opt path =
  let full = Filename.concat (Filename.dirname path) "transcript_full.jsonl" in
  Metrics_io.read_file_opt full

let read_interactions_of_file sf =
  match Metrics_io.read_file_opt sf.sf_path with
  | None -> []
  | Some text ->
      (match sf.sf_harness with
       | "agy" ->
           let full_text = read_full_text_opt sf.sf_path in
           Agy_tx.parse_interactions ?full_text text
       | "claude" -> Claude_tx.parse_interactions text
       | "pi" -> Pi_tx.parse_interactions text
       | _ -> [])

let query_file sf ~around ~window =
  match Metrics_io.read_file_opt sf.sf_path with
  | None -> []
  | Some text ->
      (match sf.sf_harness with
       | "agy" ->
           let full_text = read_full_text_opt sf.sf_path in
           Agy_tx.query_window ?full_text ~around ~window text
       | "claude" -> Claude_tx.query_window ~around ~window text
       | "pi" -> Pi_tx.query_window ~around ~window text
       | _ -> [])

let expand_phases_json ~sid ~harness ~first_seen ~phases_raw : Warden.quest_session_event list =
  let parsed =
    try
      match Yojson.Safe.from_string phases_raw with
      | `List xs ->
          List.filter_map (function
            | `Assoc _ as j ->
                let phase = Util.get_str j "phase" "" in
                let ts = Util.get_int j "ts" 0 in
                if phase <> "" then
                  Some { Warden.qse_sid = sid; qse_harness = harness; qse_phase = phase; qse_ts = ts }
                else None
            | _ -> None) xs
      | _ -> []
    with Yojson.Json_error _ | Yojson.Safe.Util.Type_error _ -> [] in
  if parsed <> [] then parsed
  else
    let ts = match Tx.seconds first_seen with Some f -> int_of_float f | None -> 0 in
    [ { Warden.qse_sid = sid; qse_harness = harness; qse_phase = "init"; qse_ts = ts } ]

let with_repo_db_read ~default f =
  let db_path = Db.resolve_path () in
  if db_path <> ":memory:" && not (Sys.file_exists db_path) then default
  else
    try
      let repo_root = Repo_store.resolve_main_root (current_root ()) in
      Db.with_db ~path:db_path (fun db ->
          match Repo_store.resolve_repo_id_for_read_in db repo_root with
          | None -> default
          | Some repo_id -> f db repo_id)
    with Db.Error _ | Sqlite3.Error _ | Sys_error _ -> default

let read_quest_session_events q =
  with_repo_db_read ~default:[] (fun db repo_id ->
      Db.query_rows db
        "SELECT session_id, harness, first_seen_at, phases_json \
         FROM quest_sessions \
         WHERE repo_id = ? AND quest = ? \
         ORDER BY first_seen_at ASC;"
        [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT q ]
      |> List.concat_map (fun row ->
             expand_phases_json
               ~sid:(Db.data_to_str row.(0))
               ~harness:(Db.data_to_str row.(1))
               ~first_seen:(Db.data_to_str row.(2))
               ~phases_raw:(Db.data_to_str row.(3))))

let read_session_quest_markers ~sid =
  with_repo_db_read ~default:[] (fun db repo_id ->
      Db.query_rows db
        "SELECT quest, first_seen_at, phases_json \
         FROM quest_sessions \
         WHERE repo_id = ? AND session_id = ? \
         ORDER BY first_seen_at ASC;"
        [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT sid ]
      |> List.concat_map (fun row ->
             let quest = Db.data_to_str row.(0) in
             expand_phases_json ~sid ~harness:""
               ~first_seen:(Db.data_to_str row.(1))
               ~phases_raw:(Db.data_to_str row.(2))
             |> List.filter_map (fun (e : Warden.quest_session_event) ->
                    if e.qse_ts > 0 then Some (quest, float_of_int e.qse_ts)
                    else None)))

let group_events_by_sid events =
  let tbl = Hashtbl.create 8 in
  List.iter (fun (e : Warden.quest_session_event) ->
      let prev = Option.value (Hashtbl.find_opt tbl e.qse_sid) ~default:[] in
      Hashtbl.replace tbl e.qse_sid (prev @ [ e ])) events;
  tbl

let file_mentions_quest q text =
  Warden.retro_mentions_quest q text

let retro_file_targets_quest q ?full_text text =
  let direct =
    file_mentions_quest q text
    && List.exists (Warden.retro_line_targets_quest q) (String.split_on_char '\n' text) in
  if direct then true
  else
    match full_text with
    | Some ft when Tx.contains text "truncated_fields" && file_mentions_quest q ft ->
        let (markers, _) = Warden.extract_transcript_quest_markers ~full_text:ft text in
        List.exists (fun (m : Warden.step_marker) -> m.sm_quest = q) markers
    | _ -> false

let infer_retro_phase text =
  if Warden.has_red_ink_marker text then "red-ink"
  else if Tx.contains text "e handoff" || Tx.contains text "e grade" then "induct"
  else if Tx.contains text "feedback.json" || Tx.contains text "bp3 release" then "fin"
  else "init"

let first_mention_ts ?(retro = false) ?full_text q text =
  let lines = String.split_on_char '\n' text in
  let ts_of_line line =
    try
      let j = Yojson.Safe.from_string line in
      let raw =
        match Yojson.Safe.Util.member "created_at" j with
        | `String s when s <> "" -> s
        | _ ->
            (match Yojson.Safe.Util.member "timestamp" j with
             | `String s -> s
             | _ -> "") in
      Tx.seconds raw
    with Yojson.Json_error _ | Yojson.Safe.Util.Type_error _ -> None in
  let line_matches line =
    if retro then Warden.retro_line_targets_quest q line
    else file_mentions_quest q line in
  let rec scan = function
    | [] -> None
    | line :: rest ->
        if line_matches line then
          (match ts_of_line line with Some _ as hit -> hit | None -> scan rest)
        else scan rest in
  match scan lines with
  | Some _ as hit -> hit
  | None ->
      (match full_text with
       | Some ft when Tx.contains text "truncated_fields" ->
           let (markers, step_ts) = Warden.extract_transcript_quest_markers ~full_text:ft text in
           (match List.find_opt (fun (m : Warden.step_marker) -> m.sm_quest = q) markers with
            | Some m ->
                Option.map snd (List.find_opt (fun (s, _) -> s = m.sm_step) step_ts)
            | None -> None)
       | _ -> None)

let earliest_event_ts (evs : Warden.quest_session_event list) =
  match evs with
  | [] -> None
  | hd :: tl ->
      let earliest = List.fold_left (fun acc (e : Warden.quest_session_event) ->
          Int.min acc e.qse_ts) hd.Warden.qse_ts tl in
      Some (float_of_int earliest)

let strip_run_prefix run =
  match String.index_opt run ':' with
  | Some i when i + 1 < String.length run -> String.sub run (i + 1) (String.length run - i - 1)
  | _ -> run

let full_text_for_sf sf =
  if sf.sf_harness = "agy" then read_full_text_opt sf.sf_path else None

let discover_quest_sessions_with ~allow_retro_scan q all_files =
  let events = read_quest_session_events q in
  let by_sid = group_events_by_sid events in
  let matched = ref [] in
  let seen = Hashtbl.create 16 in
  List.iter (fun sf ->
      match Hashtbl.find_opt by_sid sf.sf_sid with
      | Some evs ->
          Hashtbl.replace seen sf.sf_sid ();
          let event_min_ts = earliest_event_ts evs in
          let full_text = full_text_for_sf sf in
          let mention_min_ts =
            Option.bind (Metrics_io.read_file_opt sf.sf_path) (first_mention_ts ?full_text q) in
          let min_ts = Warden.session_turn_floor ~event_min_ts ~mention_min_ts () in
          matched := (sf, evs, "init", min_ts) :: !matched
      | None -> ()) all_files;
  if allow_retro_scan then
    List.iter (fun sf ->
        if not (Hashtbl.mem seen sf.sf_sid) then
          match Metrics_io.read_file_opt sf.sf_path with
          | Some text ->
              let full_text = full_text_for_sf sf in
              if retro_file_targets_quest q ?full_text text then begin
                Hashtbl.replace seen sf.sf_sid ();
                let min_ts =
                  Warden.session_turn_floor ~event_min_ts:None
                    ~mention_min_ts:(first_mention_ts ~retro:true ?full_text q text) () in
                matched := (sf, [], infer_retro_phase text, min_ts) :: !matched
              end
          | None -> ()) all_files;
  List.rev !matched

let discover_quest_sessions_in ~allow_retro_scan q ~ds ~pds ~ads =
  let (all_files, ws) = list_all_session_files_in ~ds ~pds ~ads in
  (discover_quest_sessions_with ~allow_retro_scan q all_files, ws)

let discover_quest_sessions ~allow_retro_scan q ~dirs ~pi_dirs ~agy_dirs =
  let (all_files, ws) = list_all_session_files ~dirs ~pi_dirs ~agy_dirs in
  (discover_quest_sessions_with ~allow_retro_scan q all_files, ws)

let latest_fin_event_ts (evs : Warden.quest_session_event list) =
  List.fold_left (fun acc (e : Warden.quest_session_event) ->
      if e.qse_phase = "fin" then
        let t = float_of_int e.qse_ts in
        match acc with None -> Some t | Some prev -> Some (Float.max prev t)
      else acc) None evs

let quest_ledger_window q =
  match Store.fold_quest q with
  | None -> None
  | Some (qrow, qs, _, _, q_text) ->
      let nodes = Store.list_nodes q in
      let all_entries =
        Warden.entries_of_text q_text
        @ List.concat_map (fun n -> Warden.entries_of_text (Metrics_io.node_text q n)) nodes in
      let bounds =
        List.fold_left (fun acc (e : Warden.ledger_entry) ->
            match Tx.seconds e.le_ts with
            | None -> acc
            | Some t ->
                match acc with
                | None -> Some (t, t)
                | Some (lo, hi) -> Some (Float.min lo t, Float.max hi t))
          None all_entries in
      match bounds with
      | None -> None
      | Some (first_ts, last_ts) ->
          let st = Option.value (quest_status_on_disk q) ~default:"" in
          let sqlite_terminal =
            qrow.Store_db.q_status = "landed"
            || qrow.Store_db.q_status = "canceled"
            || qs.Store.st = "deleted" in
          let all_nodes_terminal =
            nodes <> []
            && List.for_all (fun n ->
                   match Store.fold_node q n with
                   | Some (_, ns, _) -> ns.st = "landed" || ns.st = "deleted"
                   | None -> false) nodes in
          let lw_terminal =
            sqlite_terminal || st = "landed" || st = "canceled" || all_nodes_terminal in
          Some { Warden.lw_first_ts = first_ts; lw_last_ts = last_ts; lw_terminal }

type session_scan_cache = {
  sc_texts : (string, string option * string option) Hashtbl.t;
  sc_turns : (string, Tx.human_turn list) Hashtbl.t;
  sc_markers : (string, Warden.step_marker list) Hashtbl.t;
}

let create_session_scan_cache () = {
  sc_texts = Hashtbl.create 16;
  sc_turns = Hashtbl.create 16;
  sc_markers = Hashtbl.create 16;
}

let cached_texts cache sf =
  match Hashtbl.find_opt cache.sc_texts sf.sf_path with
  | Some pair -> pair
  | None ->
      let text = Metrics_io.read_file_opt sf.sf_path in
      let full_text = if text <> None then full_text_for_sf sf else None in
      let pair = (text, full_text) in
      Hashtbl.replace cache.sc_texts sf.sf_path pair;
      pair

let cached_turns cache sf =
  match Hashtbl.find_opt cache.sc_turns sf.sf_path with
  | Some ts -> ts
  | None ->
      let ts = read_interactions_of_file sf in
      Hashtbl.replace cache.sc_turns sf.sf_path ts;
      ts

let cached_session_markers cache sf =
  match Hashtbl.find_opt cache.sc_markers sf.sf_path with
  | Some ms -> ms
  | None ->
      let (text_opt, full_text) = cached_texts cache sf in
      let (tx_markers, step_ts) =
        match text_opt with
        | Some text -> Warden.extract_transcript_quest_markers ?full_text text
        | None -> ([], []) in
      let sql_ts_markers = read_session_quest_markers ~sid:sf.sf_sid in
      let sql_step_markers =
        Warden.project_ts_markers_to_steps ~step_ts sql_ts_markers in
      let merged =
        (tx_markers @ sql_step_markers)
        |> List.stable_sort (fun (a : Warden.step_marker) b -> Int.compare a.sm_step b.sm_step) in
      Hashtbl.replace cache.sc_markers sf.sf_path merged;
      merged

let is_cold_subagent_turns (turns : Tx.human_turn list) =
  match turns with
  | first :: _ -> Warden.is_cold_subagent_prompt first.Tx.ht_human_said
  | [] -> false

(* Single shared session-turn loader used by load_human_log_quest,
   count_quest_human_turns_fast, and load_red_ink_human_turns so window bounds
   and multi-quest ownership partitioning never drift across callers (Ticket #37). *)
let load_quest_turns_for_session ~cache ~q ~lw ~sf ~evs ?session_floor ~phase ?after_step () =
  let turns = cached_turns cache sf in
  if is_cold_subagent_turns turns then []
  else
    let floor =
      match session_floor with
      | Some _ as sf_opt -> sf_opt
      | None ->
          let event_min_ts = earliest_event_ts evs in
          let (text_opt, full_text) = cached_texts cache sf in
          let mention_min_ts =
            Option.bind text_opt (first_mention_ts ?full_text q) in
          Warden.session_turn_floor ~event_min_ts ~mention_min_ts () in
    let fin_max_ts = latest_fin_event_ts evs in
    let (min_ts, max_ts) =
      Warden.quest_window_bounds ~ledger_window:lw ~fin_max_ts ~session_floor:floor ~phase () in
    let markers = cached_session_markers cache sf in
    Warden.filter_turns_for_quest_in_session ~quest:q ?min_ts ?max_ts ?after_step ~markers turns

(* O(1) count for default bp3 warden: reads ONLY SQLite quest_sessions
   plus already-joined trace paths — never scans all transcripts on disk.
   Applies the exact same shared session-ownership + ledger-window loader
   as human-log so multi-quest sessions report matching turn counts. *)
let count_quest_human_turns_fast ~quests ~q_evs ~ds ~pds ~ads =
  let events_by_q_sid = Hashtbl.create 16 in
  let any_sids = Hashtbl.create 16 in
  let joined_by_q = Hashtbl.create 16 in
  List.iter (fun q ->
      let evs = read_quest_session_events q in
      let by_sid = group_events_by_sid evs in
      Hashtbl.iter (fun sid s_evs ->
          Hashtbl.replace any_sids sid ();
          Hashtbl.replace events_by_q_sid (q, sid) s_evs) by_sid) quests;
  List.iter (fun (qe : Warden.quest_evidence) ->
      List.iter (fun (tr : Tx.joined_trace) ->
          if tr.jt_path <> "" then begin
            let prev = Option.value (Hashtbl.find_opt joined_by_q qe.qe_quest) ~default:[] in
            if not (List.exists (fun (p, _) -> p = tr.jt_path) prev) then
              Hashtbl.replace joined_by_q qe.qe_quest ((tr.jt_path, tr.jt_run) :: prev)
          end) qe.qe_traces) q_evs;
  if Hashtbl.length any_sids = 0 && Hashtbl.length joined_by_q = 0 then (0, [])
  else
    let files_by_sid = Hashtbl.create 16 in
    let scan_ws =
      if Hashtbl.length any_sids > 0 then begin
        let (files, ws) = list_all_session_files_in ~ds ~pds ~ads in
        List.iter (fun sf ->
            if Hashtbl.mem any_sids sf.sf_sid then
              let prev = Option.value (Hashtbl.find_opt files_by_sid sf.sf_sid) ~default:[] in
              Hashtbl.replace files_by_sid sf.sf_sid (sf :: prev)) files;
        ws
      end else [] in
    let cache = create_session_scan_cache () in
    let kept_keys = Hashtbl.create 64 in
    List.iter (fun q ->
        let lw = quest_ledger_window q in
        let seen_paths = Hashtbl.create 8 in
        let count_sf sf evs =
          if not (Hashtbl.mem seen_paths sf.sf_path) then begin
            Hashtbl.replace seen_paths sf.sf_path ();
            let kept = load_quest_turns_for_session ~cache ~q ~lw ~sf ~evs ~phase:None () in
            List.iter (fun (ht : Tx.human_turn) ->
                Hashtbl.replace kept_keys (sf.sf_sid, ht.ht_step, ht.ht_source) ()) kept
          end in
        Hashtbl.iter (fun (eq, sid) evs ->
            if eq = q then
              match Hashtbl.find_opt files_by_sid sid with
              | Some sfs -> List.iter (fun sf -> count_sf sf evs) sfs
              | None -> ()) events_by_q_sid;
        (match Hashtbl.find_opt joined_by_q q with
         | None -> ()
         | Some pairs ->
             List.iter (fun (p, run) ->
                 let harness =
                   if String.starts_with ~prefix:"agy:" run then "agy"
                   else if String.starts_with ~prefix:"pi:" run then "pi"
                   else "claude" in
                 let sid = strip_run_prefix run in
                 let evs = Option.value (Hashtbl.find_opt events_by_q_sid (q, sid)) ~default:[] in
                 let sf = { sf_sid = sid; sf_harness = harness; sf_path = p; sf_mtime = 0. } in
                 count_sf sf evs) pairs)) quests;
    (Hashtbl.length kept_keys, scan_ws)

let load_human_log_quest q ~phase ~after_step ~limit ~dirs ~pi_dirs ~agy_dirs =
  let (discovered, ws) = discover_quest_sessions ~allow_retro_scan:true q ~dirs ~pi_dirs ~agy_dirs in
  let lw = quest_ledger_window q in
  let cache = create_session_scan_cache () in
  let human_discovered =
    List.filter
      (fun (sf, _, _, _) -> not (is_cold_subagent_turns (cached_turns cache sf)))
      discovered in
  let sessions = List.map (fun (sf, _, _, _) -> sf.sf_sid) human_discovered in
  let raw =
    List.concat_map (fun (sf, evs, fallback, session_floor) ->
        let step_markers =
          if evs <> [] then []
          else
            match fst (cached_texts cache sf) with
            | Some text -> Warden.infer_session_step_phases text
            | None -> [] in
        load_quest_turns_for_session ~cache ~q ~lw ~sf ~evs ?session_floor ~phase ?after_step ()
        |> List.map (fun (ht : Tx.human_turn) ->
               let turn_phase =
                 if evs <> [] then Warden.assign_phase ~turn_ts:ht.ht_ts ~events:evs ~fallback
                 else Warden.assign_phase_by_step ~step:ht.ht_step ~markers:step_markers ~fallback in
               { Warden.i_phase = turn_phase;
                 i_session_id = sf.sf_sid; i_harness = sf.sf_harness;
                 i_step = ht.ht_step; i_ts = ht.ht_ts; i_iso = ht.ht_iso;
                 i_source = ht.ht_source; i_agent_asked = ht.ht_agent_asked;
                 i_human_said = ht.ht_human_said; i_nearby_edges = ht.ht_nearby_edges }))
      human_discovered in
  let (interactions, truncated) = Warden.build_human_log ?phase ~limit raw in
  (sessions, interactions, truncated, ws)

let find_human_session_file ~sid ~dirs ~pi_dirs ~agy_dirs =
  let (files, ws) = list_all_session_files ~dirs ~pi_dirs ~agy_dirs in
  if sid <> "latest" then
    let picked =
      Option.map (fun sf -> (sf, read_interactions_of_file sf)) (pick_session_file ~sid files) in
    (picked, ws)
  else
    let sorted =
      List.sort
        (fun a b ->
          let c = Float.compare b.sf_mtime a.sf_mtime in
          if c <> 0 then c else String.compare b.sf_sid a.sf_sid)
        files in
    let picked =
      List.find_map
        (fun sf ->
          let turns = read_interactions_of_file sf in
          if is_cold_subagent_turns turns then None else Some (sf, turns))
        sorted in
    (picked, ws)

let load_human_log_session sid ~phase ~after_step ~limit ~dirs ~pi_dirs ~agy_dirs =
  let (sf_opt, ws) = find_human_session_file ~sid ~dirs ~pi_dirs ~agy_dirs in
  match sf_opt with
  | None -> (None, ws)
  | Some (sf, turns) ->
      if is_cold_subagent_turns turns then
        (Some (sf.sf_sid, [], [], false), ws)
      else
        let step_markers =
          match Metrics_io.read_file_opt sf.sf_path with
          | Some text -> Warden.infer_session_step_phases text
          | None -> [] in
        let raw =
          turns
          |> Warden.filter_turns_in_window ?after_step
          |> List.map (fun (ht : Tx.human_turn) ->
                 let turn_phase =
                   Warden.assign_phase_by_step ~step:ht.ht_step ~markers:step_markers ~fallback:"standalone" in
                 { Warden.i_phase = turn_phase;
                   i_session_id = sf.sf_sid; i_harness = sf.sf_harness;
                   i_step = ht.ht_step; i_ts = ht.ht_ts; i_iso = ht.ht_iso;
                   i_source = ht.ht_source; i_agent_asked = ht.ht_agent_asked;
                   i_human_said = ht.ht_human_said; i_nearby_edges = ht.ht_nearby_edges }) in
        let (interactions, truncated) = Warden.build_human_log ?phase ~limit raw in
        (Some (sf.sf_sid, [ sf.sf_sid ], interactions, truncated), ws)

let load_query_session sid ~around ~window ~dirs ~pi_dirs ~agy_dirs =
  let (sf_opt, ws) = find_session_file ~sid ~dirs ~pi_dirs ~agy_dirs in
  match sf_opt with
  | None -> (None, ws)
  | Some sf -> (Some (sf.sf_sid, sf.sf_harness, query_file sf ~around ~window), ws)

let load_session_evidence sid ~dirs ~pi_dirs ~agy_dirs =
  let (sf_opt, ws) = find_session_file ~sid ~dirs ~pi_dirs ~agy_dirs in
  match sf_opt with
  | None -> (None, ws)
  | Some sf ->
      let text = Option.value (Metrics_io.read_file_opt sf.sf_path) ~default:"" in
      let (cost, events, run) = match sf.sf_harness with
        | "agy" ->
            let full_text = read_full_text_opt sf.sf_path in
            let tx = Agy_tx.parse ~conv_id:sf.sf_sid ?full_text text in
            (Agy_tx.cost tx, tx.tool_events, "agy:" ^ sf.sf_sid)
        | "claude" ->
            let tx = Claude_tx.parse text in
            (Claude_tx.cost tx, tx.tool_events, "claude:" ^ sf.sf_sid)
        | "pi" ->
            let tx = Pi_tx.parse text in
            (Pi_tx.cost tx, tx.tool_events, "pi:" ^ sf.sf_sid)
        | _ ->
            ({ Tx.wall_s = 0.; active_s = 0.; tool_calls = 0; context_end = 0; tokens_in = 0;
               tokens_out = 0; tokens_cache_read = 0; tokens_cache_write = 0;
               model = "unknown"; tool_s = 0.; tool_errors = 0; turns = 0 }, [], sf.sf_sid) in
      let tr = {
        Tx.jt_node = "(session)"; jt_cycle = 0; jt_role = "session";
        jt_path = sf.sf_path; jt_run = run; jt_context_end = cost.context_end;
        jt_turns = cost.turns; jt_tool_errors = cost.tool_errors;
        jt_events = events; jt_user_steps = [];
      } in
      let turns = read_interactions_of_file sf in
      let ht_count = if is_cold_subagent_turns turns then 0 else List.length turns in
      let qe = {
        Warden.qe_quest = ""; qe_nodes = []; qe_open_desks = [];
        qe_post_land_commits = []; qe_traces = [ tr ];
        qe_scratchpad_gotchas = [];
        qe_quest_spec = None;
        qe_red_ink_events = [];
        qe_red_ink_current_items = [];
        qe_red_ink_current_metrics = None;
        qe_red_ink_human_turns = [];
      } in
      let ev = {
        Warden.ev_scope = "session"; ev_active_quests = [];
        ev_parallel_waves = []; ev_quests = [ qe ];
        ev_has_repo_config = true; ev_grade_wall_s = None;
        ev_execution_graders = Backpack.default_execution_graders;
        ev_human_turns_count = ht_count;
        ev_feedback_records = [];
        ev_warnings = ws;
      } in
      (Some (sf.sf_sid, ev), ws)

(* ---------- load quest & repo evidence ---------- *)

let load_quest_spec_opt q =
  Option.bind (read_opt (quest_json_path q)) (fun raw -> Result.to_option (Quest_spec.parse_string raw))

let feedback_text_for q =
  match read_opt (feedback_json_path q) with
  | Some text -> Some text
  | None ->
      let work_ref = "refs/heads/" ^ Layout.work_branch q in
      let rel = Layout.quests_root ^ "/" ^ q ^ "/" ^ Layout.feedback_json_file in
      git_show work_ref rel

let load_feedback_records ~quests =
  List.sort_uniq String.compare (quest_dirs () @ quests)
  |> List.filter_map (fun q ->
       match feedback_text_for q with
       | Some text -> Warden.parse_feedback_json ~quest:q text
       | None -> None)

let load_red_ink_human_turns q ~events ~ds ~pds ~ads =
  let lw = quest_ledger_window q in
  let cache = create_session_scan_cache () in
  let (raw_discovered, w1) =
    discover_quest_sessions_in ~allow_retro_scan:true q ~ds ~pds ~ads in
  let discovered =
    List.map (fun (sf, evs, _, session_floor) -> (sf, evs, session_floor)) raw_discovered in
  let (sid_entries, w2) =
    match Red_ink.fold ~target_kind:Red_ink.Quest ~target_slug:q events with
    | Ok sess ->
        (match sess.s_session_id with
         | Some sid ->
             let (sf_opt, w_sid) = find_session_file_in ~sid ~ds ~pds ~ads in
             (match sf_opt with
              | Some sf ->
                  if List.exists (fun (d_sf, _, _) -> d_sf.sf_path = sf.sf_path) discovered then ([], w_sid)
                  else ([ (sf, [], None) ], w_sid)
              | None -> ([], w_sid))
         | None -> ([], []))
    | Error _ -> ([], []) in
  let dedup_entries =
    List.fold_left (fun acc (sf, evs, floor) ->
        if List.exists (fun (x, _, _) -> x.sf_path = sf.sf_path) acc then acc
        else (sf, evs, floor) :: acc)
      [] (discovered @ sid_entries)
    |> List.rev in
  let red_ink_start_ts =
    match Red_ink.latest_run_events events with
    | ev :: _ when ev.ev_kind = Red_ink.Start -> Tx.seconds ev.ev_ts
    | _ -> None in
  let ri_floor =
    Warden.session_turn_floor ~event_min_ts:red_ink_start_ts ~mention_min_ts:None () in
  let clamp_floor session_floor =
    match session_floor, ri_floor with
    | Some a, Some b -> Some (Float.min a b)
    | (Some _ as a), None -> a
    | None, b -> b in
  let turns =
    List.concat_map (fun (sf, evs, session_floor) ->
        load_quest_turns_for_session ~cache ~q ~lw ~sf ~evs
          ?session_floor:(clamp_floor session_floor)
          ~phase:(Some "red-ink") ())
      dedup_entries in
  (turns, Metrics_io.dedup_warnings (w1 @ w2))

(* Ticket #53: all-or-nothing numstat churn across unique handed-off commits.
   Binary '-' fields count as 0. Returns None if there are no handoff commits
   or if any unique commit cannot be resolved or parsed. *)
let parse_numstat_lines out =
  Option.map
    (List.fold_left
       (fun (adds, dels) (_, stat) ->
          match stat with
          | Some (a, d) -> (adds + a, dels + d)
          | None -> (adds, dels))
       (0, 0))
    (parse_numstat_entries out)

let handoff_commit_shas (entries : Warden.ledger_entry list) =
  List.filter_map
    (fun (e : Warden.ledger_entry) ->
      if (not e.le_refused) && e.le_edge = "handoff" then
        match e.le_commit with
        | Some c when String.trim c <> "" -> Some (String.trim c)
        | _ -> None
      else None)
    entries
  |> List.sort_uniq String.compare

let node_diff_churn (entries : Warden.ledger_entry list) =
  match handoff_commit_shas entries with
  | [] -> None
  | shas ->
      let rec sum adds dels = function
        | [] -> Some (adds, dels)
        | sha :: rest ->
            let out, code = git_out [ "show"; "--numstat"; "--format="; sha ] in
            if code <> 0 then None
            else
              (match parse_numstat_lines out with
               | None -> None
               | Some (a, d) -> sum (adds + a) (dels + d) rest) in
      sum 0 0 shas

(* Ticket #61: all-or-nothing count of unique non-doc/non-skill files across
   unique handed-off commits. Returns None if there are no handoff commits or
   if any commit fails to resolve. *)
let is_doc_or_skill_path path =
  let p = String.trim path in
  String.starts_with ~prefix:"docs/" p
  || String.starts_with ~prefix:"skills/" p
  || Filename.check_suffix (String.lowercase_ascii p) ".md"

let node_code_files (entries : Warden.ledger_entry list) =
  match handoff_commit_shas entries with
  | [] -> None
  | shas ->
      let rec collect acc = function
        | [] ->
            let unique = List.sort_uniq String.compare acc in
            Some (List.length (List.filter (fun p -> not (is_doc_or_skill_path p)) unique))
        | sha :: rest ->
            let out, code = git_out [ "show"; "--name-only"; "--format="; "-m"; "--first-parent"; sha ] in
            if code <> 0 then None
            else
              let files =
                String.split_on_char '\n' out
                |> List.map String.trim
                |> List.filter (fun s -> s <> "") in
              collect (files @ acc) rest in
      collect [] shas

let load_quest q ~resolved =
  let has_ledger = Store.fold_quest q <> None in
  let quest_spec = load_quest_spec_opt q in
  let nodes =
    if not has_ledger then []
    else
      Store.list_nodes q
      |> List.map (fun node ->
             let text = Metrics_io.node_text q node in
             let entries = Warden.entries_of_text text in
             let (state, kind) = match Store.fold_node q node with
               | Some (_, s, _) -> (s.st, Store.node_kind_to_string s.node_kind)
               | None -> ("todo", "code") in
             let samples = Metrics_io.read_samples q node in
             let diff_churn = node_diff_churn entries in
             let lane =
               match Option.bind quest_spec (fun spec -> Quest_spec.find_node spec node) with
               | Some ns ->
                   let l = String.lowercase_ascii (String.trim ns.Quest_spec.lane) in
                   if l = "" then None else Some l
               | None -> None in
             let code_files = node_code_files entries in
             { Warden.ne_node = node; ne_kind = kind; ne_state = state;
               ne_entries = entries; ne_samples = samples;
               ne_diff_churn = diff_churn;
               ne_lane = lane; ne_code_files = code_files }) in
  let open_desks = open_desks_for q in
  let post_land = if has_ledger then post_land_commits_for q nodes else [] in
  let (traces, w_traces) =
    match resolved with
    | None -> ([], [])
    | Some (ds, pds, ads) ->
        if not has_ledger then ([], [])
        else Metrics_io.joined_traces q ~dirs:ds ~pi_dirs:pds ~agy_dirs:ads in
  let scratchpad_gotchas =
    Scratchpad_io.read_folded q |> Scratchpad.active_gotchas in
  let red_ink_events =
    Red_ink_io.load_all_events_for_target ~root:(current_root ())
      ~target_kind:Red_ink.Quest ~target_slug:q in
  let (red_ink_current_items, red_ink_current_metrics) =
    if red_ink_events = [] then ([], None)
    else
      let q_path = quest_json_path q in
      let ri_path = Red_ink_io.red_ink_copy_of q_path in
      let raw_opt =
        match read_opt ri_path with
        | Some _ as s -> s
        | None -> read_opt q_path in
      match raw_opt with
      | Some raw -> (Red_ink.flatten_shape_scope raw, Red_ink.spec_metrics_of_json raw)
      | None -> ([], None) in
  let (red_ink_human_turns, w_ri) =
    match resolved with
    | None -> ([], [])
    | Some (ds, pds, ads) ->
        if red_ink_events = [] then ([], [])
        else load_red_ink_human_turns q ~events:red_ink_events ~ds ~pds ~ads in
  let qe = {
    Warden.qe_quest = q; qe_nodes = nodes; qe_open_desks = open_desks;
    qe_post_land_commits = post_land; qe_traces = traces;
    qe_scratchpad_gotchas = scratchpad_gotchas;
    qe_quest_spec = quest_spec;
    qe_red_ink_events = red_ink_events;
    qe_red_ink_current_items = red_ink_current_items;
    qe_red_ink_current_metrics = red_ink_current_metrics;
    qe_red_ink_human_turns = red_ink_human_turns;
  } in
  (qe, Metrics_io.dedup_warnings (w_traces @ w_ri))

let load_parallel_waves ~root ~active =
  if List.length active <= 1 then []
  else
    let active_maps =
      Result.value ~default:[] (Map_store.list_active_maps ~root) in
    List.filter_map (fun (r : Map_store.map_row) ->
      try
        let map_branch =
          Quest_map_io.resolve_map_branch ~root ~slug:r.mr_slug None in
        match Quest_map_io.load_map_from_ref_r ~root ~slug:r.mr_slug map_branch with
        | Error _ -> None
        | Ok lm ->
            let facts =
              Quest_map_io.collect_facts_with ~fast:true ~root
                ~spec:lm.lm_spec ~map_branch in
            let ev = Quest_map.evaluate lm.lm_spec facts in
            Quest_map.valid_parallel_wave_group ~active_quests:active lm.lm_spec facts ev
      with Gitx.Verdict _ -> None)
      active_maps

let load ~scope ~quests ~no_sessions ~dirs ~pi_dirs ~agy_dirs =
  let (has_cfg, grade_wall_s, execution_graders) =
    match Backpack.load_opt (current_root ()) with
    | Ok (Some cfg) ->
        (true, Option.map float_of_int cfg.warden_grade_wall_s, cfg.execution_graders)
    | Ok None -> (false, None, Backpack.default_execution_graders)
    | Error detail ->
        err Names.e_invalid_config
          (`Assoc [("file", json_str Layout.manifest_file); ("detail", json_str detail)])
          ("Invalid " ^ Layout.manifest_file ^ ": " ^ detail) 1 in
  let active = active_quests () in
  let parallel_waves = load_parallel_waves ~root:(current_root ()) ~active in
  let (resolved, dir_ws) =
    if no_sessions then (None, [])
    else
      let (ds, pds, ads, ws) = Metrics_io.resolve_dirs ~dirs ~pi_dirs ~agy_dirs in
      (Some (ds, pds, ads), ws) in
  let loaded_quests = List.map (load_quest ~resolved) quests in
  let q_evs = List.map fst loaded_quests in
  let q_ws = List.concat_map snd loaded_quests in
  let (ht_count, ht_ws) =
    match resolved with
    | None -> (0, [])
    | Some (ds, pds, ads) ->
        count_quest_human_turns_fast ~quests ~q_evs ~ds ~pds ~ads in
  let fb_records = load_feedback_records ~quests in
  let warnings = Metrics_io.dedup_warnings (dir_ws @ q_ws @ ht_ws) in
  { Warden.ev_scope = scope; ev_active_quests = active;
    ev_parallel_waves = parallel_waves; ev_quests = q_evs;
    ev_has_repo_config = has_cfg; ev_grade_wall_s = grade_wall_s;
    ev_execution_graders = execution_graders;
    ev_human_turns_count = ht_count;
    ev_feedback_records = fb_records;
    ev_warnings = warnings }
