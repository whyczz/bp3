(* map_store — thin SQLite CRUD for active map FSM (`maps` + append-only
   `map_events`, schema v3). Lives in bp3_map (one-way dep on bp3_db,
   bp3_repo, bp3_quest). Pure event-fold rules stay in Quest_map.
   All operations return ('a, Gitx.cli_err) result and never raise Verdict. *)

open Gitx
open Syntax.Result_syntax

type map_row = {
  mr_slug : string;
  mr_status : Quest_map.map_status;
  mr_branch : string;
  mr_current_wave : int;
  mr_started_at : string;
  mr_landed_at : string option;
}

let wrap_db_r f : ('a, cli_err) result =
  try f ()
  with
  | Db.Error (code, j) -> Store.cli_error_of_db_error code j
  | Sqlite3.Error m ->
      cli_error Names.e_db_error (`Assoc [ ("detail", json_str m) ]) ("SQLite error: " ^ m) 1

let status_of_db s =
  match Quest_map.map_status_of_string s with
  | Some st -> st
  | None -> Quest_map.Map_active

let opt_text = function
  | Some s when s <> "" -> Sqlite3.Data.TEXT s
  | _ -> Sqlite3.Data.NULL

let opt_int = function
  | Some n -> Sqlite3.Data.INT (Int64.of_int n)
  | None -> Sqlite3.Data.NULL

let row_of_sql (row : Sqlite3.Data.t array) =
  {
    mr_slug = Db.data_to_str row.(0);
    mr_status = status_of_db (Db.data_to_str row.(1));
    mr_branch = Db.data_to_str row.(2);
    mr_current_wave = max 1 (Db.data_to_int row.(3));
    mr_started_at = Db.data_to_str row.(4);
    mr_landed_at = Db.data_to_str_opt row.(5);
  }

let event_of_sql (row : Sqlite3.Data.t array) : Quest_map.map_event =
  {
    me_id = Db.data_to_int row.(0);
    me_ts = Db.data_to_str row.(1);
    me_edge = Db.data_to_str row.(2);
    me_wave = Db.data_to_int_opt row.(3);
    me_quest = Db.data_to_str_opt row.(4);
    me_commit_sha = Db.data_to_str_opt row.(5);
    me_decider = Db.data_to_str_opt row.(6);
    me_reason = Db.data_to_str row.(7);
  }

let with_repo_read_r ~root ~default f : ('a, cli_err) result =
  let db_path = Db.resolve_path () in
  if db_path <> ":memory:" && not (Sys.file_exists db_path) then Ok default
  else
    wrap_db_r (fun () ->
        let repo_root = Repo_store.resolve_main_root root in
        Db.with_db ~path:db_path (fun db ->
            match Repo_store.resolve_repo_id_for_read_in db repo_root with
            | None -> Ok default
            | Some repo_id -> Ok (f db repo_id)))

let with_repo_write_r ~root f : ('a, cli_err) result =
  let db_path = Db.resolve_path () in
  let repo_root = Repo_store.resolve_main_root root in
  wrap_db_r (fun () ->
      Db.with_db ~path:db_path (fun db ->
          let repo_id = Repo_store.resolve_repo_id_for_write_in db ~db_path repo_root in
          Db.with_tx_immediate db (fun db -> f db repo_id)))

let get_map_in db ~repo_id slug =
  match
    Db.query_rows db
      "SELECT slug, status, map_branch, current_wave, started_at, landed_at \
       FROM maps WHERE repo_id = ? AND slug = ?;"
      [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT slug ]
  with
  | row :: _ -> Some (row_of_sql row)
  | [] -> None

let append_event_in db ~repo_id ~slug ~edge ?wave ?quest ?commit_sha ?decider ~reason () =
  let ts = Db.now_ts () in
  Db.exec_params db
    "INSERT INTO map_events \
     (repo_id, map_slug, ts, edge, wave, quest, commit_sha, decider, reason) \
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);"
    [
      Sqlite3.Data.INT (Int64.of_int repo_id);
      Sqlite3.Data.TEXT slug;
      Sqlite3.Data.TEXT ts;
      Sqlite3.Data.TEXT edge;
      opt_int wave;
      opt_text quest;
      opt_text commit_sha;
      opt_text decider;
      Sqlite3.Data.TEXT reason;
    ]

let get_map ~root slug =
  with_repo_read_r ~root ~default:None (fun db repo_id ->
      get_map_in db ~repo_id slug)

let maps_in db repo_id =
      Db.query_rows db
        "SELECT slug, status, map_branch, current_wave, started_at, landed_at \
         FROM maps WHERE repo_id = ? ORDER BY slug ASC;"
        [ Sqlite3.Data.INT (Int64.of_int repo_id) ]
      |> List.map row_of_sql

let list_maps ~root = with_repo_read_r ~root ~default:[] maps_in

let active_in db repo_id =
      Db.query_rows db
        "SELECT slug, status, map_branch, current_wave, started_at, landed_at \
         FROM maps WHERE repo_id = ? AND status = 'active' ORDER BY slug ASC;"
        [ Sqlite3.Data.INT (Int64.of_int repo_id) ]
      |> List.map row_of_sql

let list_active_maps ~root = with_repo_read_r ~root ~default:[] active_in

let events_in db repo_id slug =
  Db.query_rows db
        "SELECT id, ts, edge, wave, quest, commit_sha, decider, reason \
         FROM map_events WHERE repo_id = ? AND map_slug = ? ORDER BY id ASC;"
        [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT slug ]
      |> List.map event_of_sql

let list_events ~root slug =
  with_repo_read_r ~root ~default:[] (fun db repo_id -> events_in db repo_id slug)

type policy = { revision : string; target : string; terminal : string; graph : string }

let invalid slug message =
  cli_error Names.e_invalid_spec (`Assoc ["map", json_str slug]) message 1

let policy_reason p =
  `Assoc ["v", `Int 1; "kind", `String "policy"; "target", json_str p.target;
          "terminal", json_str p.terminal; "graph", json_str p.graph]
  |> Yojson.Safe.to_string

(* A caller can supply prose on legacy edges but never an engine opening. *)
let policy_of_events slug events =
  let pins = List.filter (fun (e:Quest_map.map_event) ->
      e.me_edge = "wave_start" && e.me_decider = Some "bp3.policy") events in
  match pins with
  | [] -> Ok None
  | [{me_commit_sha=Some revision; me_reason; _}] ->
      let decode =
        let open Json_decode in
        let+ target = req_non_empty_string "target"
        and+ terminal = req_non_empty_string "terminal"
        and+ graph = req_non_empty_string "graph" in
        {revision; target; terminal; graph} in
      (match Json_decode.run_string decode me_reason with
       | Ok p when policy_reason p = me_reason -> Ok (Some p)
       | _ -> invalid slug "Invalid integration policy opening")
  | _ -> invalid slug "Conflicting integration policy openings"

let git_read root path args =
  Code_lookup_io.git ~env:(Unix.environment ()) ~run:Code_lookup_io.run_git
    ~cwd:root ~path args

let fresh_tip ~root branch =
  let name = "refs/heads/" ^ branch in
  let* out = git_read root name ["for-each-ref"; "--format=%(refname) %(objectname)"; name] in
  match String.split_on_char '\n' out |> List.find_opt (String.starts_with ~prefix:(name ^ " ")) with
  | None -> Ok None
  | Some line ->
      match String.split_on_char ' ' line with
      | [_; sha] when Code_lookup_io.object_id sha -> Ok (Some sha)
      | _ -> invalid branch "Invalid branch tip"

let blob ~root ~commit path =
  Code_lookup_io.read_blob ~env:(Unix.environment ()) ~run:Code_lookup_io.run_git
    ~root ~commit path

let optional_blob root revision path =
  match revision with
  | None -> Ok None
  | Some commit ->
      let* entry = git_read root path ["ls-tree"; "-z"; "-l"; commit; "--"; path] in
      if entry = "" then Ok None
      else
        let* _,oid,size = Code_lookup_io.tree_entry path entry in
        let* bytes = git_read root path ["cat-file";"blob";oid] in
        if String.length bytes = size then Ok (Some bytes)
        else invalid path "Incomplete blob"

(* Read configuration from the committed default branch, never from the
   candidate. A checkout override is not a change to the approval root. *)
let bad_config msg = cli_error Names.e_invalid_config (`Assoc []) msg 1

let committed_target root head =
  let* manifest = optional_blob root head Layout.manifest_file in
  match manifest with
  | None -> Ok None
  | Some raw ->
      match Backpack.parse raw with
      | Ok cfg -> Ok cfg.release_target
      | Error msg -> bad_config msg

let independent name = name <> "" && not (List.exists (fun prefix ->
  String.starts_with ~prefix name) ["map/";"quest/";"draft/"])

type approval_root = Default of string | Ambiguous of string option list

let custom_default ~read_tip root =
  let* names = git_read root "branches"
      ["for-each-ref"; "--format=%(refname:strip=2)"; "refs/heads/"] in
  let branches = List.filter independent (String.split_on_char '\n' names) in
  let inspect acc branch =
    let* heads, targets = acc in
    let* tip = read_tip branch in
    let* target = committed_target root tip in
    Ok (tip::heads, target::targets) in
  let* heads, targets = List.fold_left inspect (Ok ([],[])) branches in
  match List.sort_uniq compare targets, branches with
  | [Some target], _ when List.mem target branches -> Ok (Default target)
  | [None], [name] -> Ok (Default name)
  | ([None] | [None;Some _]), _ ->
      let declared = List.find_map Fun.id targets in
      let agrees checkout = checkout = declared &&
        Option.fold ~none:true ~some:(fun t -> List.mem t branches) declared in
      (match Backpack.load_opt root with
       | Ok cfg when agrees (Option.bind cfg (fun c -> c.Backpack.release_target)) ->
           Ok (Ambiguous heads)
       | Ok _ -> bad_config "Checkout cannot select an ambiguous approval root"
       | Error msg -> bad_config msg)
  | _ -> bad_config "Conflicting, missing or managed approval target"

let approval_root ~read_tip root =
  let* master = read_tip "master" in
  if master <> None then Ok (Default "master") else
  let* main = read_tip "main" in
  if main <> None then Ok (Default "main") else custom_default ~read_tip root

let target_branch ~read_tip root default =
  let* head = read_tip default in
  let* configured = committed_target root head in
  let trusted = Option.value configured ~default in
  if not (independent trusted) then bad_config "A managed branch cannot approve itself"
  else match Backpack.load_opt root with
  | Error msg -> bad_config msg
  | Ok (Some cfg) when Option.value cfg.release_target ~default <> trusted ->
      bad_config "Release target differs from committed configuration"
  | Ok _ -> Ok trusted

let legacy_metadata =
  let open Json_decode in
  let track _ = strict_object ~scope:"track" ~allowed:["id";"quests";"title"]
    (let+ id = req_non_empty_string "id"
     and+ _ = field "quests" (list_items ~field:"quests" (fun _ -> value)) in id) in
  strict_object ~scope:"legacy map"
    ~allowed:["version";"map";"title";"tldr";"status";"tracks"]
    (let+ slug = req_non_empty_string "map"
     and+ tracks = field "tracks" (non_empty_list ~field:"tracks" track) in
     slug, tracks)

let policy_book slug bytes =
  match Quest_map.parse_string bytes with
  | Ok spec when spec.id = slug ->
      (match Quest_map.integration_terminal spec with
       | Ok terminal -> Ok (Some (spec, terminal))
       | Error msg -> invalid slug msg)
  | _ ->
      (* Legacy desk metadata predates the full Book format. *)
      match Json_decode.run_string legacy_metadata bytes with
      | Ok (id, tracks) when id = slug && not (List.mem "integration" tracks) -> Ok None
      | _ -> invalid slug "Invalid integration map Book"

let map_at ~root slug revision =
  let path = Layout.maps_dir ^ "/" ^ slug ^ "/" ^ Layout.map_file in
  let* bytes = optional_blob root revision path in
  match bytes with None -> Ok None | Some raw -> policy_book slug raw

let select_policy ~slug ~target ~tip ~approved ~candidate ~checkout ~pin ~allow_pin =
  let terminal = function Some (_, Some _) -> true | _ -> false in
  match approved, tip with
  | Some (spec, Some sink), Some revision ->
      let graph = Quest_map.graph_digest spec in
      let matches = function
        | Some (other, Some q) -> q = sink && Quest_map.graph_digest other = graph
        | _ -> false in
      if not (matches candidate) || not (matches checkout) then
        invalid slug "Integration track or topology differs from the approved map"
      else (match pin with
        | Some p when p.target = target && p.graph = graph && p.terminal = sink -> Ok pin
        | None when allow_pin -> Ok (Some {revision; target; terminal=sink; graph})
        | _ -> invalid slug "Missing or conflicting policy; verify the baseline and use map start")
  | _ when pin <> None || terminal candidate || terminal checkout ->
      invalid slug "Missing approved integration map"
  | _ -> Ok None

let resolve_policy ?base ?expected ~root ~slug ~branch ~allow_pin events =
  let require_tip select tip = match expected with
    | Some pair when Some (select pair)<>tip ->
        cli_error Names.e_stale_world (`Assoc ["map",json_str slug]) "Reviewed ref changed" 1
    | _ -> Ok () in
  let* pin = policy_of_events slug events in
  let canonical = Layout.map_branch slug in
  let* source = fresh_tip ~root canonical in
  let* () = require_tip fst source in
  let revision = match source with Some _ -> source | None -> base in
  let* candidate = map_at ~root slug revision in
  let path = Filename.concat root (Layout.maps_dir ^ "/" ^ slug ^ "/" ^ Layout.map_file) in
  let* checkout =
    if Sys.file_exists path then
      let* bytes = read_file_r path in
      policy_book slug bytes
    else Ok None in
  let candidate = if revision = None && allow_pin && pin = None then checkout else candidate in
  let read_tip name =
    let* tip = fresh_tip ~root name in
    let* () = match pin with
      | Some p when p.target=name -> require_tip snd tip
      | _ -> Ok () in
    Ok tip in
  let* authority = approval_root ~read_tip root in
  let* policy = match authority with
    | Default default ->
        let* target = target_branch ~read_tip root default in
        let* tip = fresh_tip ~root target in
        let* () = require_tip snd tip in
        let* approved = map_at ~root slug tip in
        select_policy ~slug ~target ~tip ~approved ~candidate ~checkout ~pin ~allow_pin
    | Ambiguous heads ->
        (* No branch wins by enumeration order. Only unanimous absence of
           reviewed policy permits an ordinary operation. *)
        let ordinary = function Some (_,Some _) -> false | _ -> true in
        let inspect acc head =
          let* prior = acc in
          let+ book = map_at ~root slug head in prior && ordinary book in
        let* legacy = List.fold_left inspect (Ok true) heads in
        if legacy && ordinary checkout && ordinary candidate && pin = None then Ok None
        else bad_config "No unambiguous committed default branch for integration policy" in
  if policy <> None && branch <> canonical then invalid slug "Use the canonical integration branch"
  else Ok policy

type promotion = {
  source : string; target_branch : string; base_tip : string; stamped : string;
  tag : string option; tag_object : string option; members : string list;
  bump : string; release_kind : string;
}

let promotion_reason p =
  let optional = function None -> `Null | Some s -> json_str s in
  `Assoc ["v",`Int 1;"kind",json_str "promotion";"source",json_str p.source;
          "target",json_str p.target_branch;"base",json_str p.base_tip;"tip",json_str p.stamped;
          "tag",optional p.tag;"object",optional p.tag_object;
          "members",`List (List.map json_str p.members);"bump",json_str p.bump;
          "release_kind",json_str p.release_kind] |> Yojson.Safe.to_string

(* No writer can follow a claim except its settlement. Only an engine
   opening after the policy pin can establish that fence. *)
let outstanding slug events =
  let* policy = policy_of_events slug events in
  match policy,List.rev events with
  | Some p,({Quest_map.me_edge="wave_start";me_decider=Some "bp3.promotion";_} as e)::_ ->
      let decode =
        let open Json_decode in
        let+ source = req_non_empty_string "source"
        and+ target_branch = req_non_empty_string "target"
        and+ base_tip = req_non_empty_string "base"
        and+ stamped = req_non_empty_string "tip"
        and+ tag = opt_field "tag" (non_empty_string ~field:"tag")
        and+ tag_object = opt_field "object" (non_empty_string ~field:"object")
        and+ members = string_list_field ~allow_empty:false "members"
        and+ bump = req_non_empty_string "bump"
        and+ release_kind = req_non_empty_string "release_kind" in
        {source;target_branch;base_tip;stamped;tag;tag_object;members;bump;release_kind} in
      (match Json_decode.run_string decode e.me_reason with
       | Ok c when promotion_reason c=e.me_reason && c.target_branch=p.target &&
           e.me_commit_sha=Some c.stamped && Option.is_some c.tag=Option.is_some c.tag_object ->
           Ok (Some (e.me_id,c))
       | _ -> invalid slug "Malformed promotion claim")
  | _ -> Ok None

let unclaimed slug events =
  let* claim = outstanding slug events in
  match claim with
  | None -> Ok ()
  | Some (id,_) -> cli_error Names.e_not_ready (`Assoc ["map",json_str slug;"claim",`Int id])
      "Reconcile the pending promotion before changing the map." 1

let check_member_cancellation ~root ~quest =
  with_repo_read_r ~root ~default:(Ok ()) (fun db repo_id ->
    List.fold_left (fun acc row ->
      let* () = acc in
      let slug = row.mr_slug in
      let* claim = outstanding slug (events_in db repo_id slug) in
      match claim with
      | Some (_,p) when List.mem quest p.members ->
          cli_error Names.e_not_ready (`Assoc ["map",json_str slug;"quest",json_str quest])
            "Member promotion pending; reconcile before cancellation." 1
      | _ -> Ok ()) (Ok ()) (active_in db repo_id))
  |> Result.join

let ensure_policy ?expected db ~repo_id ~root ~slug row =
  let events = events_in db repo_id slug in
  let* () = unclaimed slug events in
  let+ _ = resolve_policy ?expected ~root ~slug ~branch:row.mr_branch ~allow_pin:false events in ()

let pin_in db ~repo_id ~slug ~wave events policy =
  match policy with
  | Some p when policy_of_events slug events = Ok None ->
      append_event_in db ~repo_id ~slug ~edge:"wave_start" ~wave ~decider:"bp3.policy"
        ~commit_sha:p.revision ~reason:(policy_reason p) ()
  | _ -> ()

let list_events_in db ~repo_id ~slug = events_in db repo_id slug

let illegal_map_edge_r ~slug ~status ~edge =
  cli_error Names.e_illegal_edge
    (`Assoc
      [
        ("map", json_str slug);
        ("status", json_str (Quest_map.map_status_to_string status));
        ("edge", json_str edge);
      ])
    (Printf.sprintf "Cannot run %s on map %s in state %s." edge slug
       (Quest_map.map_status_to_string status))
    1

let check_can_start ~root ~slug ~base =
  let* existing = get_map ~root slug in
  match existing with
  | Some r when r.mr_status = Quest_map.Map_landed || r.mr_status = Quest_map.Map_canceled ->
      illegal_map_edge_r ~slug ~status:r.mr_status ~edge:"start"
  | _ ->
      let* events = list_events ~root slug in
      let* () = unclaimed slug events in
      let branch = Layout.map_branch slug in
      let* source = fresh_tip ~root branch in
      let* _ = resolve_policy ~base ~root ~slug ~branch ~allow_pin:(existing = None) events in
      Ok (source = None)

(* Activation and release must not cross between the last membership
   read and recording promotion. Use one nonblocking lock across worktrees,
   outside SQLite and independent of the nested desk cleanup lock. *)
let with_repository_lock ~mode ~root f =
  let* common = Worktree.common_dir_at root in
  let* fd =
    try
      let path = Filename.concat common "bp3-promotion.lock" in
      let fd = Unix.openfile path [Unix.O_RDWR;Unix.O_CREAT;Unix.O_CLOEXEC] 0o600 in
      (try Unix.lockf fd mode 0; Ok fd
       with Unix.Unix_error (code,fn,arg) ->
         Unix.close fd; raise (Unix.Unix_error (code,fn,arg)))
    with Unix.Unix_error _ ->
      cli_error Names.e_stale_world (`Assoc []) "Cannot acquire repository promotion lock." 1 in
  Fun.protect ~finally:(fun () -> Unix.close fd) f

let with_promotion_lock ~root f = with_repository_lock ~mode:Unix.F_TLOCK ~root f
let with_membership_lock ~root f =
  if Git_discover.discover root = None then f ()
  else with_repository_lock ~mode:Unix.F_LOCK ~root f

let upstream events =
  List.find_map (fun e -> match e.Quest_map.me_edge,e.me_decider with
    | "wave_start",Some "bp3.upstream" -> e.me_commit_sha
    | _ -> None) events

(* A late first allocation can start from a newer approved target. Never
   infer that boundary from today's moving target or a pre-existing branch. *)
let allocation_base ~root ~slug ~allocation events policy =
  match policy,allocation with
  | Some p,Some base when base<>p.revision && upstream events=None &&
      List.for_all (fun e -> List.mem e.Quest_map.me_edge ["start";"quest_unlocked"] ||
        (e.me_edge="wave_start" && e.me_decider=Some "bp3.policy")) events ->
      let* target = fresh_tip ~root p.target in
      let* source = fresh_tip ~root (Layout.map_branch slug) in
      if target<>Some base || source<>Some base then Ok None else
      let+ missing = git_read root slug ["rev-list";"--max-count=1";p.revision;"--not";base;"--"] in
      if missing="" then Some base else None
  | _ -> Ok None

let start_locked ~allocation ~explicit ~root ~slug ~branch ~decider ~reason : (map_row * bool, cli_err) result =
  with_repo_write_r ~root (fun db repo_id ->
      let row = get_map_in db ~repo_id slug in
      let events = events_in db repo_id slug in
      let* () = unclaimed slug events in
      let* policy = resolve_policy ~root ~slug ~branch ~allow_pin:(explicit || row = None) events in
      match row with
      | Some r when r.mr_status = Quest_map.Map_active ->
          let* source = fresh_tip ~root branch in
          if policy <> None && (r.mr_branch <> branch || source = None) then
            invalid slug "Bootstrap requires the recorded map branch"
          else (
            let* base = allocation_base ~root ~slug ~allocation events policy in
            pin_in db ~repo_id ~slug ~wave:r.mr_current_wave events policy;
            Option.iter (fun commit_sha ->
              append_event_in db ~repo_id ~slug ~edge:"wave_start" ~wave:r.mr_current_wave
                ~commit_sha ~decider:"bp3.upstream" ~reason:"Verified allocation target" ()) base;
            Ok (r, true))
      | Some r ->
          illegal_map_edge_r ~slug ~status:r.mr_status ~edge:"start"
      | None ->
          let ts = Db.now_ts () in
          Db.exec_params db
            "INSERT INTO maps (repo_id, slug, status, map_branch, current_wave, started_at, landed_at) \
             VALUES (?, ?, 'active', ?, 1, ?, NULL);"
            [
              Sqlite3.Data.INT (Int64.of_int repo_id);
              Sqlite3.Data.TEXT slug;
              Sqlite3.Data.TEXT branch;
              Sqlite3.Data.TEXT ts;
            ];
          append_event_in db ~repo_id ~slug ~edge:"start" ~wave:1 ~decider ~reason ();
          pin_in db ~repo_id ~slug ~wave:1 events policy;
          let r =
            {
              mr_slug = slug;
              mr_status = Quest_map.Map_active;
              mr_branch = branch;
              mr_current_wave = 1;
              mr_started_at = ts;
              mr_landed_at = None;
            } in
          Ok (r, false))

let start_map ~explicit ~root ~slug ~branch ~decider ~reason =
  with_promotion_lock ~root (fun () ->
    start_locked ~allocation:None ~explicit ~root ~slug ~branch ~decider ~reason)

let start_if_needed ~allocation ~root ~slug ~branch : (unit, cli_err) result =
  let map_file =
    Filename.concat (Filename.concat (Filename.concat root Layout.maps_dir) slug) Layout.map_file in
  if Sys.file_exists map_file && not (Sys.is_directory map_file) then
    let+ _ = start_locked ~allocation ~explicit:false ~root ~slug ~branch ~decider:"auto" ~reason:"desk prepare --map" in
    ()
  else Ok ()

let active_row_in db ~repo_id ~slug ~edge =
  match get_map_in db ~repo_id slug with
  | Some r when r.mr_status = Quest_map.Map_active -> Ok r
  | Some r -> illegal_map_edge_r ~slug ~status:r.mr_status ~edge
  | None -> illegal_map_edge_r ~slug ~status:Quest_map.Map_proposed ~edge

let require_active_in ~root db ~repo_id ~slug ~edge =
  let* row = active_row_in db ~repo_id ~slug ~edge in
  let+ () = ensure_policy db ~repo_id ~root ~slug row in row

let unlock_quest ~root ~slug ~quest ~decider ~reason : (map_row, cli_err) result =
  with_repo_write_r ~root (fun db repo_id ->
      let* r = require_active_in ~root db ~repo_id ~slug ~edge:"unlock" in
      append_event_in db ~repo_id ~slug ~edge:"quest_unlocked"
        ~wave:r.mr_current_wave ~quest ~decider ~reason ();
      Ok r)

(* Serialize compare-and-append. A retry after losing the reply is a read,
   not another edge, even when the map has since advanced. *)
let checkpoint ~root ~slug ~edge ~quest ~wave ~commit_sha ~events ~verify append =
  with_repo_write_r ~root (fun db repo_id ->
      let* r = require_active_in ~root db ~repo_id ~slug ~edge in
      let current = list_events_in db ~repo_id ~slug in
      let same_key (e : Quest_map.map_event) =
        e.me_edge = edge && e.me_quest = quest
        && (quest <> None || e.me_wave = Some wave) in
      let stale () =
        cli_error Names.e_stale_world
          (`Assoc [ ("map", json_str slug); ("current_wave", `Int r.mr_current_wave) ])
          "Checkpoint changed or conflicts with recorded history; re-read map r and map wave." 1 in
      match List.find_opt same_key (List.rev current) with
      | Some e when e.me_commit_sha = Some commit_sha ->
          Ok (r, Option.value e.me_wave ~default:wave, true)
      | Some _ -> stale ()
      | None when wave <> r.mr_current_wave || current <> events -> stale ()
      | None ->
          let* () = verify r.mr_branch in
          Ok (append db repo_id r, wave, false))

let record_quest_started ~root ~slug ~quest ~wave ~commit_sha ~events ~verify =
  with_repo_write_r ~root (fun db repo_id ->
      let* r = require_active_in ~root db ~repo_id ~slug ~edge:"quest_started" in
      let current = list_events_in db ~repo_id ~slug in
      let* pin = policy_of_events slug current in
      let* () = match pin with
        | Some p when p.terminal = quest -> invalid slug "Terminal starts require a reservation"
        | _ -> Ok () in
      (* A sibling desk changes no dependency or unlock. Only compare
         checkpoint evidence; deduplicate starts against the full log. *)
      let evidence = List.filter (fun e ->
        e.Quest_map.me_edge <> "quest_started" || e.me_wave <> Some wave) in
      if r.mr_current_wave <> wave || evidence current <> evidence events then
        cli_error Names.e_stale_world (`Assoc [ "map", json_str slug ])
          "Map changed during desk preparation. Re-read the current wave." 1
      else
        let+ () = verify r.mr_branch in
        if not (List.exists (fun e ->
          e.Quest_map.me_edge = "quest_started" && e.me_wave = Some wave
          && e.me_quest = Some quest) current) then
          append_event_in db ~repo_id ~slug ~edge:"quest_started"
            ~wave ~quest ~commit_sha ~decider:"auto"
            ~reason:"quest desk started on map branch" ())

let record_merged ~root ~slug ~quest ~wave ~commit_sha ~decider ~reason ~events ~verify =
  checkpoint ~root ~slug ~edge:"quest_merged" ~quest:(Some quest) ~wave ~commit_sha
    ~events ~verify (fun db repo_id r ->
      append_event_in db ~repo_id ~slug ~edge:"quest_merged"
        ~wave ~quest ~commit_sha ~decider ~reason ();
      r)

let record_wave_pass ~root ~slug ~wave ~commit_sha ~decider ~reason ~events ~verify =
  checkpoint ~root ~slug ~edge:"wave_pass" ~quest:None ~wave ~commit_sha
    ~events ~verify (fun db repo_id r ->
      let next_wave = wave + 1 in
      Db.exec_params db
        "UPDATE maps SET current_wave = ? WHERE repo_id = ? AND slug = ?;"
        [
          Sqlite3.Data.INT (Int64.of_int next_wave);
          Sqlite3.Data.INT (Int64.of_int repo_id);
          Sqlite3.Data.TEXT slug;
        ];
      append_event_in db ~repo_id ~slug ~edge:"wave_pass"
        ~wave ~commit_sha ~decider ~reason ();
      { r with mr_current_wave = next_wave })

(* Only the policy pin starts the trusted suffix. Caller reasons never select
   a transition. Gate records are canonical, so unknown/duplicate keys fail. *)
type wave_record =
  | Opened of string * string
  | Allocating of int * string * string * string
  | Pending of int * string * string * string
  | Passed of int * string
  | Unresolved of int * string list
  | Challenged of int * string list * string
  | Invalidated of int

let wave_reason note op =
  let kind,fields = match op with
    | Opened (subject,directory) -> "open", ["subject",json_str subject;"directory",json_str directory]
    | (Allocating (attempt,receipt,desk,digest) | Pending (attempt,receipt,desk,digest)) as op ->
        (match op with Allocating _ -> "allocate" | _ -> "review"),
        ["attempt",`Int attempt;"receipt",json_str receipt;"desk",json_str desk;"digest",json_str digest]
    | Passed (id,receipt) -> "pass", ["attempt",`Int id;"receipt",json_str receipt]
    | Unresolved (id,children) -> "unresolved",
        ["attempt",`Int id;"children",`List (List.map json_str children)]
    | Challenged (id,child,result) -> "challenge",
        ["attempt",`Int id;"children",`List (List.map json_str child);"result",json_str result]
    | Invalidated id -> "spent", ["attempt",`Int id] in
  `Assoc (["v",`Int 1;"kind",json_str kind;"reason",json_str note] @ fields)
  |> Yojson.Safe.to_string

let decode_wave slug raw =
  let decode =
    let open Json_decode in
    let* kind = req_non_empty_string "kind" in
    let attempt = field "attempt" (int ~field:"attempt") in
    let+ note = req_non_empty_string "reason"
    and+ op = (match kind with
      | "open" ->
          let+ subject = req_non_empty_string "subject" and+ dir = req_non_empty_string "directory" in
          Opened (subject,dir)
      | "allocate" | "review" ->
          let+ id = attempt and+ receipt = req_non_empty_string "receipt"
          and+ desk = req_non_empty_string "desk" and+ digest = req_non_empty_string "digest" in
          if kind="allocate" then Allocating (id,receipt,desk,digest)
          else Pending (id,receipt,desk,digest)
      | "pass" -> let+ id = attempt and+ receipt = req_non_empty_string "receipt" in Passed (id,receipt)
      | "unresolved" ->
          let+ id = attempt and+ children = string_list_field ~allow_empty:true "children" in
          Unresolved (id,children)
      | "challenge" ->
          let+ id = attempt and+ child = string_list_field ~allow_empty:true "children"
          and+ result = req_non_empty_string "result" in Challenged (id,child,result)
      | "spent" -> let+ id = attempt in Invalidated id
      | _ -> fun _ -> Error ["unknown wave operation"]) in
    note,op in
  match Json_decode.run_string decode raw with
  | Ok (note,op) when wave_reason note op=raw -> Ok (note,op)
  | _ -> invalid slug "Malformed wave record"

(* A correction is reserved atomically with node creation. Only a checked
   second parent can close the reservation. No caller reason is a link. *)
type correction = { owner:string; original:string; fix:string; prior:string; base:string; wave:int }

let correction_reason c =
  Yojson.Safe.to_string (`Assoc ["v",`Int 1;"kind",json_str "correction";
    "original",json_str c.original;"fix",json_str c.fix;"prior",json_str c.prior])

let reframe_reason original =
  Yojson.Safe.to_string (`Assoc ["v",`Int 1;"kind",json_str "reframe";"original",json_str original])

(* A mapped correction covers the entire pinned scope of one original.
   A sibling's proof cannot release this hold. *)
let reframe_scopes events =
  List.fold_left (fun held (e:Quest_map.map_event) ->
    match e.me_edge,e.me_decider,e.me_quest with
    | "wave_start",(Some "bp3.reframe" | Some "bp3.correction"),Some q ->
        let original = Json_decode.run_string (Json_decode.req_non_empty_string "original") e.me_reason in
        let scope = q,original in
        if e.me_decider=Some "bp3.reframe" then scope::List.filter ((<>) scope) held
        else List.filter ((<>) scope) held
    | _ -> held) [] events

let corrections slug events =
  let step acc (e:Quest_map.map_event) =
    let* pinned,closed,pending = acc in
    match pinned,e.me_edge,e.me_decider,pending with
    | false,"wave_start",Some "bp3.policy",_ -> Ok (true,[],None)
    | true,"wave_start",Some "bp3.correction",None ->
        let decode =
          let open Json_decode in
          let+ original = req_non_empty_string "original"
          and+ fix = req_non_empty_string "fix"
          and+ prior = req_non_empty_string "prior" in original,fix,prior in
        (match e.me_quest,e.me_commit_sha,e.me_wave,Json_decode.run_string decode e.me_reason with
         | Some owner,Some base,Some wave,Ok (original,fix,prior) ->
             let c = {owner;base;wave;original;fix;prior} in
             if correction_reason c=e.me_reason then Ok (true,closed,Some c)
             else invalid slug "Invalid correction record"
         | _ -> invalid slug "Malformed correction")
    | true,"quest_merged",Some "bp3.replace",Some c when e.me_quest=Some c.owner &&
        e.me_wave=Some c.wave && e.me_commit_sha<>None -> Ok (true,(c,e)::closed,None)
    | true,"quest_merged",Some "bp3.replace",_ | true,"wave_start",Some "bp3.correction",_ ->
        invalid slug "Unmatched correction"
    | _ -> Ok (pinned,closed,pending) in
  let+ _,closed,pending = List.fold_left step (Ok (false,[],None)) events in
  List.rev closed,pending

let public_event slug (e:Quest_map.map_event) =
  if e.me_decider<>Some "bp3.wave" then e else
    match decode_wave slug e.me_reason with
    | Ok (note,_) -> {e with me_reason=note}
    | Error _ -> e

let wave_history ~slug ~wave events =
  let rec trusted = function
    | [] -> []
    | (e:Quest_map.map_event)::rest when e.me_edge="wave_start" &&
        e.me_decider=Some "bp3.policy" -> rest
    | _::rest -> trusted rest in
  let step acc (e:Quest_map.map_event) =
    let* rows = acc in
    if e.me_wave<>Some wave || e.me_decider<>Some "bp3.wave" ||
       not (List.mem e.me_edge ["wave_start";"wave_pass"]) then Ok rows
    else
      let* _,op = decode_wave slug e.me_reason in
      let valid = match op,rows with
        | Opened _,_ -> e.me_edge="wave_start"
        | Pending (id,r,d,h), (prior,Allocating (n,x,y,z))::_ ->
            (id,r,d,h)=(n,x,y,z) && prior.Quest_map.me_commit_sha=e.me_commit_sha && e.me_edge="wave_start"
        | Invalidated id, (prior,Allocating (n,_,_,_))::_ ->
            id=n && prior.me_commit_sha=e.me_commit_sha && e.me_edge="wave_start"
        | (Allocating (id,_,_,_) | Passed (id,_) | Invalidated id), (opening,Opened _)::_ ->
            opening.Quest_map.me_id=id && opening.me_commit_sha=e.me_commit_sha &&
            e.me_edge=(match op with Passed _ -> "wave_pass" | _ -> "wave_start")
        | (Unresolved (id,_) | Challenged (id,_,_) | Invalidated id), (prior,Pending (n,_,_,_))::_
        | (Unresolved (id,_) | Challenged (id,_,_)), (prior,Unresolved (n,_))::_
        | Invalidated id, (prior,Passed (n,_))::_
        | (Passed (id,_) | Invalidated id), (prior,Challenged (n,_,_))::_ ->
            id=n && prior.me_commit_sha=e.me_commit_sha &&
            e.me_edge=(match op with Passed _ -> "wave_pass" | _ -> "wave_start")
        | _ -> false in
      (* Dispatch replaces its matching reservation in the projection only. *)
      let rest = match op,rows with Pending _,_::older -> older | _ -> rows in
      if valid then Ok ((e,op)::rest) else invalid slug "Unmatched wave record" in
  List.fold_left step (Ok []) (trusted events)

(* A gate-only pass is not a terminal challenge. Only the latest operation
   may authorize release; never search back past a spent or newer attempt. *)
let reviewed_pass ~slug ~wave events =
  let* history = wave_history ~slug ~wave events in
  match history with
  | (pass,Passed (attempt,receipt))::(_,Challenged _)::rest ->
      (match List.find_opt (fun (e,_) -> e.Quest_map.me_id=attempt) rest with
       | Some (_,Opened (subject,_)) -> Ok (Some (pass,attempt,receipt,subject))
       | _ -> invalid slug "Missing terminal review opening")
  | _ -> Ok None

let member_sessions db ~repo_id quest =
  Db.query_rows db "SELECT session_id FROM quest_sessions WHERE repo_id=? AND quest=?;"
    [Sqlite3.Data.INT (Int64.of_int repo_id);Sqlite3.Data.TEXT quest]
  |> List.filter_map (fun row -> match row.(0) with Sqlite3.Data.TEXT s -> Some s | _ -> None)

let advance_in db ~repo_id row wave =
  let next = max row.mr_current_wave (wave+1) in
  Db.exec_params db "UPDATE maps SET current_wave = ? WHERE repo_id = ? AND slug = ?;"
    [Sqlite3.Data.INT (Int64.of_int next); Sqlite3.Data.INT (Int64.of_int repo_id);
     Sqlite3.Data.TEXT row.mr_slug];
  next

let append_wave_in db ~repo_id ~slug ~wave ~commit_sha ~note op =
  let edge = match op with Passed _ -> "wave_pass" | _ -> "wave_start" in
  append_event_in db ~repo_id ~slug ~edge ~wave ~commit_sha ~decider:"bp3.wave"
    ~reason:(wave_reason note op) ();
  Int64.to_int (Sqlite3.last_insert_rowid db)

let with_wave ~root ~slug f =
  with_repo_write_r ~root (fun db repo_id ->
    let* row = active_row_in db ~repo_id ~slug ~edge:"wave-pass" in
    let events = events_in db repo_id slug in
    let* policy = policy_of_events slug events in
    let* () = unclaimed slug events in
    (* A pinned gate must first identify the opening to spend on drift. *)
    let* () = match policy with
      | Some _ -> Ok ()
      | None -> ensure_policy db ~repo_id ~root ~slug row in
    f db ~repo_id row events policy)

let ordinary_pass_in db ~repo_id row ~wave ~commit_sha ~decider ~reason =
  let next = advance_in db ~repo_id row wave in
  append_event_in db ~repo_id ~slug:row.mr_slug ~edge:"wave_pass"
    ~wave ~commit_sha ~decider ~reason ();
  next

let cancel_map ~root ~slug ~decider ~reason : (map_row, cli_err) result =
  with_repo_write_r ~root (fun db repo_id ->
      let* r = require_active_in ~root db ~repo_id ~slug ~edge:"cancel" in
      Db.exec_params db
        "UPDATE maps SET status = 'canceled' WHERE repo_id = ? AND slug = ?;"
        [
          Sqlite3.Data.INT (Int64.of_int repo_id);
          Sqlite3.Data.TEXT slug;
        ];
      append_event_in db ~repo_id ~slug ~edge:"cancel"
        ~wave:r.mr_current_wave ~decider ~reason ();
      Ok { r with mr_status = Quest_map.Map_canceled })

let spend_in db ~repo_id ~slug ~wave ~source ~attempt =
  ignore (append_wave_in db ~repo_id ~slug ~wave ~commit_sha:source
            ~note:"Release consumed terminal proof" (Invalidated attempt))

let reserve_promotion db ~repo_id ~slug ~wave ~attempt claim =
  spend_in db ~repo_id ~slug ~wave ~source:claim.source ~attempt;
  append_event_in db ~repo_id ~slug ~edge:"wave_start" ~wave ~commit_sha:claim.stamped
    ~decider:"bp3.promotion" ~reason:(promotion_reason claim) ();
  Int64.to_int (Sqlite3.last_insert_rowid db)

let check_claim db ~repo_id ~slug claim =
  let* pending = outstanding slug (events_in db repo_id slug) in
  if pending=claim then Ok ()
  else cli_error Names.e_stale_world (`Assoc ["map",json_str slug]) "Promotion claim changed." 1

let fail_claim ~root ~slug claim =
  with_repo_write_r ~root (fun db repo_id ->
    let* row = active_row_in db ~repo_id ~slug ~edge:"promote" in
    let+ () = check_claim db ~repo_id ~slug (Some claim) in
    append_event_in db ~repo_id ~slug ~edge:"wave_start" ~wave:(row.mr_current_wave-1)
      ~decider:"bp3.failed" ~reason:"Promotion failed; repeat gate and review" ())

let promote_map ~root ~slug ~claim ~branch ~commit_sha ~decider ~reason : (unit, cli_err) result =
  with_repo_write_r ~root (fun db repo_id ->
      let ts = Db.now_ts () in
      let* wave =
        match get_map_in db ~repo_id slug with
        | Some r when r.mr_status = Quest_map.Map_landed || r.mr_status = Quest_map.Map_canceled ->
            illegal_map_edge_r ~slug ~status:r.mr_status ~edge:"promote"
        | Some r ->
            let* () = check_claim db ~repo_id ~slug claim in
            let* () = match claim with
              | Some (_,c) when c.stamped=commit_sha -> Ok ()
              | Some _ -> invalid slug "Promotion tip does not match claim"
              | None -> ensure_policy db ~repo_id ~root ~slug r in
            Db.exec_params db
              "UPDATE maps SET status = 'landed', landed_at = ? WHERE repo_id = ? AND slug = ?;"
              [
                Sqlite3.Data.TEXT ts;
                Sqlite3.Data.INT (Int64.of_int repo_id);
                Sqlite3.Data.TEXT slug;
              ];
            Ok r.mr_current_wave
        | None when claim<>None -> invalid slug "Lost promotion claim"
        | None ->
            let* _ = resolve_policy ~root ~slug ~branch ~allow_pin:false [] in
            Db.exec_params db
              "INSERT INTO maps (repo_id, slug, status, map_branch, current_wave, started_at, landed_at) \
               VALUES (?, ?, 'landed', ?, 1, ?, ?);"
              [
                Sqlite3.Data.INT (Int64.of_int repo_id);
                Sqlite3.Data.TEXT slug;
                Sqlite3.Data.TEXT branch;
                Sqlite3.Data.TEXT ts;
                Sqlite3.Data.TEXT ts;
              ];
            Ok 1 in
      append_event_in db ~repo_id ~slug ~edge:"promote"
        ~wave ~commit_sha ~decider ~reason ();
      Ok ())
