(* store_db — thin SQLite persistence shell for quests, lean nodes,
   append-only ledger_events, metrics, commit_changes_cache, and flat
   .git/bp3/cache/ statusline stamps. Pure event<->JSON conversion
   preserves exact fold parity with Store.fold_ledger. *)

type quest_row = {
  q_repo_id : int;
  q_slug : string;
  q_map_slug : string option;
  q_goal_type : string;
  q_status : string;
  q_depends_on : string list;
  q_started_at : string;
  q_landed_at : string option;
  q_release_tag : string option;
  q_created_at : string;
}

type node_row = {
  n_repo_id : int;
  n_quest : string;
  n_node : string;
  n_kind : string;
  n_lane : string;
  n_depends_on : string list;
  n_state : string;
  n_cycle : int;
  n_seq : int;
  n_last_commit : string option;
  n_created_at : string;
}

type ledger_event = {
  ev_id : int;
  ev_repo_id : int;
  ev_quest : string;
  ev_node : string;
  ev_seq : int;
  ev_ts : string;
  ev_edge : string;
  ev_from_st : string;
  ev_to_st : string;
  ev_cycle : int;
  ev_commit_sha : string option;
  ev_verdict : string option;
  ev_reason : string;
  ev_harness : string;
  ev_model : string;
  ev_decider : string;
  ev_bp3_version : string;
  ev_run_id : string;
  ev_checkpoint : string option;
  ev_extra_json : string;
}

type new_event = {
  ne_ts : string;
  ne_edge : string;
  ne_from_st : string;
  ne_to_st : string;
  ne_cycle : int;
  ne_commit_sha : string option;
  ne_verdict : string option;
  ne_reason : string;
  ne_harness : string;
  ne_model : string;
  ne_decider : string;
  ne_bp3_version : string;
  ne_run_id : string;
  ne_checkpoint : string option;
  ne_extra : (string * Yojson.Safe.t) list;
}

type metric_row = {
  m_ts : string;
  m_metric : string;
  m_value_json : string;
  m_unit : string;
  m_cycle : int;
  m_run_id : string;
  m_harness : string;
  m_model : string;
}

type node_seed = {
  ns_node : string;
  ns_kind : string;
  ns_lane : string;
  ns_depends_on : string list;
  ns_event : new_event;
}

(* ---------- pure JSON / row codecs ---------- *)

let opt_text = function
  | Some s -> Sqlite3.Data.TEXT s
  | None -> Sqlite3.Data.NULL

let encode_str_list xs =
  Yojson.Safe.to_string (`List (List.map (fun s -> `String s) xs))

let decode_str_list raw =
  try
    match Yojson.Safe.from_string raw with
    | `List xs -> List.filter_map (function `String s -> Some s | _ -> None) xs
    | _ -> []
  with Yojson.Json_error _ -> []

let standard_event_keys =
  [
    "ts"; "edge"; "from"; "to"; "cycle"; "commit"; "verdict"; "reason";
    "harness"; "model"; "decider"; "bp3_version"; "run_id"; "checkpoint";
  ]

let decode_extra_assoc raw =
  try
    match Yojson.Safe.from_string raw with
    | `Assoc fs -> fs
    | _ -> []
  with Yojson.Json_error _ -> []

let event_to_json (ev : ledger_event) : Yojson.Safe.t =
  let base =
    [
      ("ts", `String ev.ev_ts);
      ("edge", `String ev.ev_edge);
      ("from", `String ev.ev_from_st);
      ("to", `String ev.ev_to_st);
      ("cycle", `Int ev.ev_cycle);
      ("commit", match ev.ev_commit_sha with Some c -> `String c | None -> `Null);
      ("verdict", match ev.ev_verdict with Some v -> `String v | None -> `Null);
      ("reason", `String ev.ev_reason);
      ("harness", `String ev.ev_harness);
      ("model", `String ev.ev_model);
      ("decider", `String ev.ev_decider);
      ("bp3_version", `String ev.ev_bp3_version);
    ]
  in
  let with_run =
    if ev.ev_run_id <> "" then base @ [ ("run_id", `String ev.ev_run_id) ] else base
  in
  let with_ckpt =
    match ev.ev_checkpoint with
    | Some c -> with_run @ [ ("checkpoint", `String c) ]
    | None -> with_run
  in
  let extras =
    decode_extra_assoc ev.ev_extra_json
    |> List.filter (fun (k, _) -> not (List.mem k standard_event_keys))
  in
  `Assoc (with_ckpt @ extras)

let events_to_ledger_text (evs : ledger_event list) : string =
  match evs with
  | [] -> ""
  | _ ->
      evs
      |> List.map (fun ev -> Yojson.Safe.to_string (event_to_json ev))
      |> String.concat "\n"

let new_event_of_json (j : Yojson.Safe.t) : (new_event, string) result =
  match j with
  | `Assoc fs ->
      let str_opt k =
        match List.assoc_opt k fs with
        | Some (`String s) -> Some s
        | _ -> None
      in
      let str_def k d = Option.value ~default:d (str_opt k) in
      let int_def k d =
        match List.assoc_opt k fs with
        | Some (`Int n) -> n
        | _ -> d
      in
      let extra =
        fs |> List.filter (fun (k, _) -> not (List.mem k standard_event_keys))
      in
      Ok
        {
          ne_ts = str_def "ts" "";
          ne_edge = str_def "edge" "";
          ne_from_st = str_def "from" "";
          ne_to_st = str_def "to" "";
          ne_cycle = int_def "cycle" 1;
          ne_commit_sha = str_opt "commit";
          ne_verdict = str_opt "verdict";
          ne_reason = str_def "reason" "";
          ne_harness = str_def "harness" "unknown";
          ne_model = str_def "model" "unknown";
          ne_decider = str_def "decider" "agent";
          ne_bp3_version = str_def "bp3_version" Gitx.bp3_version;
          ne_run_id = str_def "run_id" "";
          ne_checkpoint = str_opt "checkpoint";
          ne_extra = extra;
        }
  | _ -> Error "ledger event JSON must be an object"

let new_event_of_ledger_line line =
  try new_event_of_json (Yojson.Safe.from_string line)
  with Yojson.Json_error m -> Error m

let quest_select_cols =
  "repo_id, slug, map_slug, goal_type, status, depends_on_json, started_at, landed_at, release_tag, created_at"

let row_to_quest row =
  {
    q_repo_id = Db.data_to_int row.(0);
    q_slug = Db.data_to_str row.(1);
    q_map_slug = Db.data_to_str_opt row.(2);
    q_goal_type = Db.data_to_str row.(3);
    q_status = Db.data_to_str row.(4);
    q_depends_on = decode_str_list (Db.data_to_str row.(5));
    q_started_at = Db.data_to_str row.(6);
    q_landed_at = Db.data_to_str_opt row.(7);
    q_release_tag = Db.data_to_str_opt row.(8);
    q_created_at = Db.data_to_str row.(9);
  }

let node_select_cols =
  "repo_id, quest, node, kind, lane, depends_on_json, state, cycle, seq, last_commit, created_at"

let row_to_node row =
  {
    n_repo_id = Db.data_to_int row.(0);
    n_quest = Db.data_to_str row.(1);
    n_node = Db.data_to_str row.(2);
    n_kind = Db.data_to_str row.(3);
    n_lane = Db.data_to_str row.(4);
    n_depends_on = decode_str_list (Db.data_to_str row.(5));
    n_state = Db.data_to_str row.(6);
    n_cycle = Db.data_to_int row.(7);
    n_seq = Db.data_to_int row.(8);
    n_last_commit = Db.data_to_str_opt row.(9);
    n_created_at = Db.data_to_str row.(10);
  }

let event_select_cols =
  "id, repo_id, quest, node, seq, ts, edge, from_st, to_st, cycle, commit_sha, verdict, reason, harness, model, decider, bp3_version, run_id, checkpoint, extra_json"

let row_to_event row =
  {
    ev_id = Db.data_to_int row.(0);
    ev_repo_id = Db.data_to_int row.(1);
    ev_quest = Db.data_to_str row.(2);
    ev_node = Db.data_to_str row.(3);
    ev_seq = Db.data_to_int row.(4);
    ev_ts = Db.data_to_str row.(5);
    ev_edge = Db.data_to_str row.(6);
    ev_from_st = Db.data_to_str row.(7);
    ev_to_st = Db.data_to_str row.(8);
    ev_cycle = Db.data_to_int row.(9);
    ev_commit_sha = Db.data_to_str_opt row.(10);
    ev_verdict = Db.data_to_str_opt row.(11);
    ev_reason = Db.data_to_str row.(12);
    ev_harness = Db.data_to_str row.(13);
    ev_model = Db.data_to_str row.(14);
    ev_decider = Db.data_to_str row.(15);
    ev_bp3_version = Db.data_to_str row.(16);
    ev_run_id = Db.data_to_str row.(17);
    ev_checkpoint = Db.data_to_str_opt row.(18);
    ev_extra_json = Db.data_to_str row.(19);
  }

let stale_world_err ~quest ~node ~expected_seq ~actual_seq =
  Gitx.cli_error Names.e_stale_world
    (`Assoc
       [
         ("quest", `String quest);
         ("node", `String node);
         ("expected_seq", `Int expected_seq);
         ("actual_seq", `Int actual_seq);
       ])
    "Node sequence moved; re-read and retry." 1

let exists_err what name =
  Gitx.cli_error Names.e_exists
    (`Assoc [ (what, `String name) ])
    (Printf.sprintf "%s already exists: %s" what name) 1

exception Tx_abort of Gitx.cli_err

let with_tx_result db f =
  try
    Ok
      (Db.with_tx_immediate db (fun db ->
           match f db with
           | Ok v -> v
           | Error e -> raise (Tx_abort e)))
  with Tx_abort e -> Error e

let insert_event_in db ~repo_id ~quest ~node ~seq (ev : new_event) =
  let extra_json = Yojson.Safe.to_string (`Assoc ev.ne_extra) in
  Db.exec_params db
    "INSERT INTO ledger_events \
     (repo_id, quest, node, seq, ts, edge, from_st, to_st, cycle, commit_sha, \
      verdict, reason, harness, model, decider, bp3_version, run_id, checkpoint, extra_json) \
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);"
    [
      Sqlite3.Data.INT (Int64.of_int repo_id);
      Sqlite3.Data.TEXT quest;
      Sqlite3.Data.TEXT node;
      Sqlite3.Data.INT (Int64.of_int seq);
      Sqlite3.Data.TEXT ev.ne_ts;
      Sqlite3.Data.TEXT ev.ne_edge;
      Sqlite3.Data.TEXT ev.ne_from_st;
      Sqlite3.Data.TEXT ev.ne_to_st;
      Sqlite3.Data.INT (Int64.of_int ev.ne_cycle);
      opt_text ev.ne_commit_sha;
      opt_text ev.ne_verdict;
      Sqlite3.Data.TEXT ev.ne_reason;
      Sqlite3.Data.TEXT ev.ne_harness;
      Sqlite3.Data.TEXT ev.ne_model;
      Sqlite3.Data.TEXT ev.ne_decider;
      Sqlite3.Data.TEXT ev.ne_bp3_version;
      Sqlite3.Data.TEXT ev.ne_run_id;
      opt_text ev.ne_checkpoint;
      Sqlite3.Data.TEXT extra_json;
    ]

(* ---------- quest CRUD ---------- *)

let get_quest_in db ~repo_id ~slug =
  match
    Db.query_rows db
      ("SELECT " ^ quest_select_cols ^ " FROM quests WHERE repo_id = ? AND slug = ?;")
      [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT slug ]
  with
  | row :: _ -> Some (row_to_quest row)
  | [] -> None

let list_quests_in db ~repo_id ?status () =
  match status with
  | Some st ->
      Db.query_rows db
        ("SELECT " ^ quest_select_cols
         ^ " FROM quests WHERE repo_id = ? AND status = ? ORDER BY slug ASC;")
        [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT st ]
      |> List.map row_to_quest
  | None ->
      Db.query_rows db
        ("SELECT " ^ quest_select_cols ^ " FROM quests WHERE repo_id = ? ORDER BY slug ASC;")
        [ Sqlite3.Data.INT (Int64.of_int repo_id) ]
      |> List.map row_to_quest

let insert_quest_row_in db ~repo_id ~slug ?map_slug ~goal_type ~depends_on ~ts ~event () =
  match get_quest_in db ~repo_id ~slug with
  | Some _ -> exists_err "quest" slug
  | None ->
      Db.exec_params db
        "INSERT INTO quests \
         (repo_id, slug, map_slug, goal_type, status, depends_on_json, started_at, landed_at, release_tag, created_at) \
         VALUES (?, ?, ?, ?, 'active', ?, ?, NULL, NULL, ?);"
        [
          Sqlite3.Data.INT (Int64.of_int repo_id);
          Sqlite3.Data.TEXT slug;
          opt_text map_slug;
          Sqlite3.Data.TEXT goal_type;
          Sqlite3.Data.TEXT (encode_str_list depends_on);
          Sqlite3.Data.TEXT ts;
          Sqlite3.Data.TEXT ts;
        ];
      insert_event_in db ~repo_id ~quest:slug ~node:"" ~seq:1 event;
      Ok
        {
          q_repo_id = repo_id;
          q_slug = slug;
          q_map_slug = map_slug;
          q_goal_type = goal_type;
          q_status = "active";
          q_depends_on = depends_on;
          q_started_at = ts;
          q_landed_at = None;
          q_release_tag = None;
          q_created_at = ts;
        }

let create_quest_in db ~repo_id ~slug ?map_slug ~goal_type ~depends_on ~ts ~event () =
  with_tx_result db (fun db ->
      insert_quest_row_in db ~repo_id ~slug ?map_slug ~goal_type ~depends_on ~ts ~event ())

let next_quest_event_seq_in db ~repo_id ~slug =
  let cur =
    Db.query_int db
      "SELECT COALESCE(MAX(seq), 0) FROM ledger_events WHERE repo_id = ? AND quest = ? AND node = '';"
      [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT slug ]
  in
  cur + 1

let update_quest_status_in db ~repo_id ~slug ~status ?landed_at ?release_tag ~event () =
  with_tx_result db (fun db ->
      match get_quest_in db ~repo_id ~slug with
      | None -> Gitx.cli_not_found "quest" slug
      | Some q ->
          let next_landed_at =
            match landed_at with Some _ as v -> v | None -> q.q_landed_at
          in
          let next_release_tag =
            match release_tag with Some _ as v -> v | None -> q.q_release_tag
          in
          Db.exec_params db
            "UPDATE quests SET status = ?, landed_at = ?, release_tag = ? \
             WHERE repo_id = ? AND slug = ?;"
            [
              Sqlite3.Data.TEXT status;
              opt_text next_landed_at;
              opt_text next_release_tag;
              Sqlite3.Data.INT (Int64.of_int repo_id);
              Sqlite3.Data.TEXT slug;
            ];
          let seq = next_quest_event_seq_in db ~repo_id ~slug in
          insert_event_in db ~repo_id ~quest:slug ~node:"" ~seq event;
          Ok
            {
              q with
              q_status = status;
              q_landed_at = next_landed_at;
              q_release_tag = next_release_tag;
            })

let append_quest_event_in db ~repo_id ~slug ~event =
  with_tx_result db (fun db ->
      match get_quest_in db ~repo_id ~slug with
      | None -> Gitx.cli_not_found "quest" slug
      | Some _ ->
          let seq = next_quest_event_seq_in db ~repo_id ~slug in
          insert_event_in db ~repo_id ~quest:slug ~node:"" ~seq event;
          Ok seq)

(* ---------- lean node CRUD + BEGIN IMMEDIATE seq-CAS ---------- *)

let get_node_in db ~repo_id ~quest ~node =
  match
    Db.query_rows db
      ("SELECT " ^ node_select_cols
       ^ " FROM nodes WHERE repo_id = ? AND quest = ? AND node = ?;")
      [
        Sqlite3.Data.INT (Int64.of_int repo_id);
        Sqlite3.Data.TEXT quest;
        Sqlite3.Data.TEXT node;
      ]
  with
  | row :: _ -> Some (row_to_node row)
  | [] -> None

let list_nodes_in db ~repo_id ~quest =
  Db.query_rows db
    ("SELECT " ^ node_select_cols
     ^ " FROM nodes WHERE repo_id = ? AND quest = ? ORDER BY node ASC;")
    [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT quest ]
  |> List.map row_to_node

let insert_node_row_in db ~repo_id ~quest ~node ~kind ~lane ~depends_on ~ts ~event =
  match get_node_in db ~repo_id ~quest ~node with
  | Some _ -> exists_err "node" node
  | None ->
      Db.exec_params db
        "INSERT INTO nodes \
         (repo_id, quest, node, kind, lane, depends_on_json, state, cycle, seq, last_commit, created_at) \
         VALUES (?, ?, ?, ?, ?, ?, 'todo', 1, 1, NULL, ?);"
        [
          Sqlite3.Data.INT (Int64.of_int repo_id);
          Sqlite3.Data.TEXT quest;
          Sqlite3.Data.TEXT node;
          Sqlite3.Data.TEXT kind;
          Sqlite3.Data.TEXT lane;
          Sqlite3.Data.TEXT (encode_str_list depends_on);
          Sqlite3.Data.TEXT ts;
        ];
      insert_event_in db ~repo_id ~quest ~node ~seq:1 event;
      Ok
        {
          n_repo_id = repo_id;
          n_quest = quest;
          n_node = node;
          n_kind = kind;
          n_lane = lane;
          n_depends_on = depends_on;
          n_state = "todo";
          n_cycle = 1;
          n_seq = 1;
          n_last_commit = None;
          n_created_at = ts;
        }

let create_node_in db ~repo_id ~quest ~node ~kind ~lane ~depends_on ~ts ~event =
  with_tx_result db (fun db ->
      match get_quest_in db ~repo_id ~slug:quest with
      | None -> Gitx.cli_not_found "quest" quest
      | Some _ -> insert_node_row_in db ~repo_id ~quest ~node ~kind ~lane ~depends_on ~ts ~event)

let create_quest_with_nodes_in db ~repo_id ~slug ?map_slug ~goal_type ~depends_on ~ts ~quest_event
    ?(validate=fun _ -> Ok ()) ~nodes () =
  let open Syntax.Result_syntax in
  with_tx_result db (fun db ->
      let* () = validate db in
      let* q =
        insert_quest_row_in db ~repo_id ~slug ?map_slug ~goal_type ~depends_on ~ts
          ~event:quest_event ()
      in
      let rec seed_all acc = function
        | [] -> Ok (q, List.rev acc)
        | (s : node_seed) :: rest ->
            let* row =
              insert_node_row_in db ~repo_id ~quest:slug ~node:s.ns_node ~kind:s.ns_kind
                ~lane:s.ns_lane ~depends_on:s.ns_depends_on ~ts ~event:s.ns_event
            in
            seed_all (row :: acc) rest
      in
      seed_all [] nodes)

let read_node_events_in db ~repo_id ~quest ~node =
  Db.query_rows db
    ("SELECT " ^ event_select_cols
     ^ " FROM ledger_events WHERE repo_id = ? AND quest = ? AND node = ? ORDER BY id ASC;")
    [
      Sqlite3.Data.INT (Int64.of_int repo_id);
      Sqlite3.Data.TEXT quest;
      Sqlite3.Data.TEXT node;
    ]
  |> List.map row_to_event

let check_review_in db ~repo_id ~quest ~node cur = function
  | None -> Ok ()
  | Some check ->
      match get_quest_in db ~repo_id ~slug:quest with
      | Some { q_status = "active"; _ } when cur.n_state = "handed_off" ->
          check cur (read_node_events_in db ~repo_id ~quest ~node)
      | _ ->
          Gitx.cli_error Names.e_stale_world
            (`Assoc ["reason", `String "inactive_review"; "node", `String node])
            "Review no longer active; re-read." 1

let append_node_event_in db ~repo_id ~quest ~node ~expect_seq ~next_state ~next_cycle
    ?next_last_commit ?review_guard ~event () =
  let open Syntax.Result_syntax in
  with_tx_result db (fun db ->
      match get_node_in db ~repo_id ~quest ~node with
      | None -> Gitx.cli_not_found "node" node
      | Some cur ->
          if cur.n_seq <> expect_seq then
            stale_world_err ~quest ~node ~expected_seq:expect_seq ~actual_seq:cur.n_seq
          else
            let* () = check_review_in db ~repo_id ~quest ~node cur review_guard in
            let next_seq = cur.n_seq + 1 in
            let last_commit =
              match next_last_commit with Some _ as c -> c | None -> cur.n_last_commit
            in
            insert_event_in db ~repo_id ~quest ~node ~seq:next_seq event;
            Db.exec_params db
              "UPDATE nodes SET state = ?, cycle = ?, seq = ?, last_commit = ? \
               WHERE repo_id = ? AND quest = ? AND node = ?;"
              [
                Sqlite3.Data.TEXT next_state;
                Sqlite3.Data.INT (Int64.of_int next_cycle);
                Sqlite3.Data.INT (Int64.of_int next_seq);
                opt_text last_commit;
                Sqlite3.Data.INT (Int64.of_int repo_id);
                Sqlite3.Data.TEXT quest;
                Sqlite3.Data.TEXT node;
              ];
            Ok
              {
                cur with
                n_state = next_state;
                n_cycle = next_cycle;
                n_seq = next_seq;
                n_last_commit = last_commit;
              })

(* The identity and consumption marker live on the grade itself. Nothing
   outside the transaction can consume a run or mark the node landed. *)
let consume_grade_in db ~(row:node_row) ~next_state ~next_cycle ~event =
  let repo_id = row.n_repo_id and quest = row.n_quest and node = row.n_node in
  let extra = `Assoc event.ne_extra in
  let binding = Util.member "binding" (Util.member "evidence" extra) in
  let review_guard cur history =
    let active = List.rev history |> List.find_opt (fun ev ->
      List.mem ev.ev_edge ["prepare_grade";"reserve_grade";"grade";"block";"resume";"handoff";"delete"]) in
    let registered =
      Db.query_rows db
        "SELECT 1 FROM desks WHERE repo_id=? AND run_id=? AND quest=? AND node=? AND path=? AND ref_name=? AND detached=1 AND created_ts=?"
        [Sqlite3.Data.INT (Int64.of_int repo_id);
         Sqlite3.Data.TEXT (Util.get_str binding "run_id" "");
         Sqlite3.Data.TEXT quest;Sqlite3.Data.TEXT node;
         Sqlite3.Data.TEXT (Util.get_str binding "desk" "");
         Sqlite3.Data.TEXT (Util.get_str binding "commit" "");
         Sqlite3.Data.INT (Int64.of_int (Util.get_int (Util.member "identity" binding) "created" (-1)))] <> [] in
    match active with
    | Some ev when ev.ev_edge = "prepare_grade" && ev.ev_cycle = cur.n_cycle &&
        registered && event.ne_edge = "grade" && event.ne_commit_sha = cur.n_last_commit &&
        Util.get_int binding "cycle" 0 = cur.n_cycle &&
        Util.get_str_opt binding "commit" = cur.n_last_commit &&
        Util.member "binding" (event_to_json ev) = binding &&
        Util.get_str_opt binding "id" <> None &&
        Util.get_str_opt binding "id" = Util.get_str_opt extra "consumed" -> Ok ()
    | _ -> Gitx.cli_error Names.e_stale_world (`Assoc ["reason",`String "inactive_binding"])
        "Review changed before consumption; re-read." 1 in
  append_node_event_in db ~repo_id ~quest ~node ~expect_seq:row.n_seq
    ~next_state ~next_cycle ~event ~review_guard ()

let update_node_deps_in db ~repo_id ~quest ~node ~expect_seq ~depends_on ~event =
  with_tx_result db (fun db ->
      match get_node_in db ~repo_id ~quest ~node with
      | None -> Gitx.cli_not_found "node" node
      | Some cur ->
          if cur.n_seq <> expect_seq then
            stale_world_err ~quest ~node ~expected_seq:expect_seq ~actual_seq:cur.n_seq
          else
            let next_seq = cur.n_seq + 1 in
            insert_event_in db ~repo_id ~quest ~node ~seq:next_seq event;
            Db.exec_params db
              "UPDATE nodes SET depends_on_json = ?, seq = ? \
               WHERE repo_id = ? AND quest = ? AND node = ?;"
              [
                Sqlite3.Data.TEXT (encode_str_list depends_on);
                Sqlite3.Data.INT (Int64.of_int next_seq);
                Sqlite3.Data.INT (Int64.of_int repo_id);
                Sqlite3.Data.TEXT quest;
                Sqlite3.Data.TEXT node;
              ];
            Ok { cur with n_depends_on = depends_on; n_seq = next_seq })

(* ---------- ledger event reads ---------- *)

let read_quest_events_in db ~repo_id ~quest =
  Db.query_rows db
    ("SELECT " ^ event_select_cols
     ^ " FROM ledger_events WHERE repo_id = ? AND quest = ? AND node = '' ORDER BY id ASC;")
    [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT quest ]
  |> List.map row_to_event

let read_all_bp3_versions_in db ~repo_id =
  Db.query_rows db
    "SELECT DISTINCT bp3_version FROM ledger_events WHERE repo_id = ?;"
    [ Sqlite3.Data.INT (Int64.of_int repo_id) ]
  |> List.filter_map (fun row ->
         if Array.length row > 0 then
           let v = Db.data_to_str row.(0) in
           if v <> "" then Some v else None
         else None)

(* ---------- metrics table ---------- *)

let insert_metrics_rows_in db ~repo_id ~quest ~node (rows : metric_row list) =
  List.fold_left
    (fun (written, skipped) (m : metric_row) ->
      Db.exec_params db
        "INSERT OR IGNORE INTO metrics \
         (repo_id, quest, node, ts, metric, value_json, unit, cycle, run_id, harness, model) \
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);"
        [
          Sqlite3.Data.INT (Int64.of_int repo_id);
          Sqlite3.Data.TEXT quest;
          Sqlite3.Data.TEXT node;
          Sqlite3.Data.TEXT m.m_ts;
          Sqlite3.Data.TEXT m.m_metric;
          Sqlite3.Data.TEXT m.m_value_json;
          Sqlite3.Data.TEXT m.m_unit;
          Sqlite3.Data.INT (Int64.of_int m.m_cycle);
          Sqlite3.Data.TEXT m.m_run_id;
          Sqlite3.Data.TEXT m.m_harness;
          Sqlite3.Data.TEXT m.m_model;
        ];
      if Sqlite3.changes db > 0 then (written + 1, skipped) else (written, skipped + 1))
    (0, 0) rows

let insert_metrics_in db ~repo_id ~quest ~node (rows : metric_row list) =
  Db.with_tx_immediate db (fun db ->
      insert_metrics_rows_in db ~repo_id ~quest ~node rows)

let replace_grade_metrics_in db ~repo_id ~quest ~node ~cycles (rows : metric_row list) =
  Db.with_tx_immediate db (fun db ->
      List.iter (fun c ->
          Db.exec_params db
            "DELETE FROM metrics \
             WHERE repo_id = ? AND quest = ? AND node = ? AND cycle = ? AND metric LIKE 'grade.%';"
            [
              Sqlite3.Data.INT (Int64.of_int repo_id);
              Sqlite3.Data.TEXT quest;
              Sqlite3.Data.TEXT node;
              Sqlite3.Data.INT (Int64.of_int c);
            ]) cycles;
      insert_metrics_rows_in db ~repo_id ~quest ~node rows)

let read_metrics_in db ~repo_id ~quest ~node =
  Db.query_rows db
    "SELECT ts, metric, value_json, unit, cycle, run_id, harness, model \
     FROM metrics WHERE repo_id = ? AND quest = ? AND node = ? ORDER BY id ASC;"
    [
      Sqlite3.Data.INT (Int64.of_int repo_id);
      Sqlite3.Data.TEXT quest;
      Sqlite3.Data.TEXT node;
    ]
  |> List.map (fun row ->
         {
           m_ts = Db.data_to_str row.(0);
           m_metric = Db.data_to_str row.(1);
           m_value_json = Db.data_to_str row.(2);
           m_unit = Db.data_to_str row.(3);
           m_cycle = Db.data_to_int row.(4);
           m_run_id = Db.data_to_str row.(5);
           m_harness = Db.data_to_str row.(6);
           m_model = Db.data_to_str row.(7);
         })

(* ---------- immutable SHA-keyed commit_changes_cache ---------- *)

let get_commit_changes_in db ~repo_id ~commit_sha =
  match
    Db.query_rows db
      "SELECT changes_json FROM commit_changes_cache WHERE repo_id = ? AND commit_sha = ?;"
      [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT commit_sha ]
  with
  | row :: _ when Array.length row > 0 -> Some (decode_str_list (Db.data_to_str row.(0)))
  | _ -> None

let put_commit_changes_in db ~repo_id ~commit_sha ~changes =
  Db.exec_params db
    "INSERT OR IGNORE INTO commit_changes_cache (repo_id, commit_sha, changes_json) \
     VALUES (?, ?, ?);"
    [
      Sqlite3.Data.INT (Int64.of_int repo_id);
      Sqlite3.Data.TEXT commit_sha;
      Sqlite3.Data.TEXT (encode_str_list changes);
    ]

let get_or_compute_commit_changes_in db ~repo_id ~commit_sha ~compute =
  match get_commit_changes_in db ~repo_id ~commit_sha with
  | Some cached -> Some cached
  | None -> (
      match compute () with
      | None -> None
      | Some computed ->
          (try put_commit_changes_in db ~repo_id ~commit_sha ~changes:computed
           with Db.Error _ | Sqlite3.Error _ -> ());
          Some computed)

(* ---------- flat .git/bp3/cache/ statusline stamp + active-hint ---------- *)

let statusline_cache_dir ~git_common_dir =
  Filename.concat (Filename.concat git_common_dir "bp3") "cache"

let active_hint_path ~git_common_dir =
  Filename.concat (statusline_cache_dir ~git_common_dir) "active-quest"

let quest_stamp_path ~git_common_dir ~quest =
  Filename.concat (statusline_cache_dir ~git_common_dir) ("quest-" ^ quest ^ ".stamp")

let latest_stamp_path ~git_common_dir =
  Filename.concat (statusline_cache_dir ~git_common_dir) "latest.stamp"

let atomic_write_line ~path ~line =
  try
    let dir = Filename.dirname path in
    Db.mkdir_p dir;
    let tmp =
      Filename.concat dir (Printf.sprintf ".%s.%d.tmp" (Filename.basename path) (Unix.getpid ()))
    in
    let oc = open_out_bin tmp in
    Fun.protect
      ~finally:(fun () -> close_out_noerr oc)
      (fun () ->
        output_string oc line;
        output_char oc '\n';
        flush oc);
    Unix.rename tmp path
  with
  | Db.Error _ | Sys_error _ | Unix.Unix_error _ -> ()

let bump_statusline_stamp ~git_common_dir ~quest ~seq =
  let stamp = Printf.sprintf "%s:%d:%.6f:%d" quest seq (Unix.gettimeofday ()) (Unix.getpid ()) in
  atomic_write_line ~path:(quest_stamp_path ~git_common_dir ~quest) ~line:stamp;
  atomic_write_line ~path:(latest_stamp_path ~git_common_dir) ~line:stamp

let write_active_hint ~git_common_dir ~quest =
  atomic_write_line ~path:(active_hint_path ~git_common_dir) ~line:quest

let clear_active_hint_if_matches ~git_common_dir ~quest =
  let p = active_hint_path ~git_common_dir in
  let cur = String.trim (Gitx.read_file_or p "") in
  if cur = quest then
    try Unix.unlink p with Unix.Unix_error (Unix.ENOENT, _, _) -> ()
