(* store — identity, plans, ledger fold, and SQLite truth layer. *)
open Gitx
open Util

(* ---------- slugs / identity ---------- *)
let valid_slug s =
  let n = String.length s in
  n >= 1 &&
  (let ok c = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c = '-' in
   let rec loop i = i >= n || (ok s.[i] && loop (i + 1)) in
   ((s.[0] >= 'a' && s.[0] <= 'z') || (s.[0] >= '0' && s.[0] <= '9')) && loop 1)

let check_slug_r s = if valid_slug s then Ok () else cli_usage ("invalid slug: " ^ s)

let check_slug s = unwrap_cli_result (check_slug_r s)

let reserved_slugs = Names.all_doors @ Names.all_verbs

let check_creatable_r s =
  let open Syntax.Result_syntax in
  let* () = check_slug_r s in
  if List.mem s reserved_slugs then
    cli_usage ("reserved slug: " ^ s ^ " names a bp3 door or verb")
  else Ok ()

let check_creatable s = unwrap_cli_result (check_creatable_r s)

type decider = Agent | Human | Human_approved_llm_yolo | Human_lgtm_from_llm_session

let decider_of_string = function
  | Some "human" -> Human
  | Some "human-approved-llm-yolo" -> Human_approved_llm_yolo
  | Some "human-lgtm-from-llm-session" -> Human_lgtm_from_llm_session
  | _ -> Agent

let decider_to_string = function
  | Agent -> "agent"
  | Human -> "human"
  | Human_approved_llm_yolo -> "human-approved-llm-yolo"
  | Human_lgtm_from_llm_session -> "human-lgtm-from-llm-session"

type identity = {
  harness : string; model : string; decider : decider; decider_human : bool;
  incomplete : bool; run_id : string option;
}

let run_id_of_env () =
  match Db.getenv_opt "BP3_RUN_ID" with Some v when v <> "" -> Some v | _ -> None

let effective_run_id () = run_id_of_env ()

let stamp_run_id = function
  | `Assoc fs ->
      (match effective_run_id () with
       | Some r ->
           `Assoc (List.filter (fun (k, _) -> k <> "run_id") fs
                   @ [("run_id", json_str r)])
       | None -> `Assoc fs)
  | v -> v

let identity () =
  let h = Db.getenv_opt "BP3_HARNESS" in
  (match h with
   | Some v when v <> "" ->
       if not (List.mem v ["muse-code"; "codex"; "muse"; "human"; "claude"; "pi"; "agy"]) then
         err Names.e_identity (`Assoc [("harness", json_str v)])
           "BP3_HARNESS must be one of muse-code, codex, muse, human, claude, pi, agy." 2
   | _ -> ());
  let decider = decider_of_string (Db.getenv_opt "BP3_DECIDER") in
  let decider_human = (decider = Human) in
  let harness = match h with Some v when v <> "" -> v | _ -> "unknown" in
  let model =
    if decider_human then "none"
    else match Db.getenv_opt "BP3_MODEL" with Some v when v <> "" -> v | _ -> "unknown" in
  let incomplete = harness = "unknown" || model = "unknown" in
  { harness; model; decider; decider_human; incomplete; run_id = run_id_of_env () }

let parse_version s =
  try List.map int_of_string (String.split_on_char '.' s)
  with Failure _ -> [0]

let rec version_cmp a b =
  match a, b with
  | [], [] -> 0
  | [], _ -> version_cmp [0] b
  | _, [] -> version_cmp a [0]
  | x :: xs, y :: ys -> if x <> y then compare x y else version_cmp xs ys

let version_major v = match parse_version v with m :: _ -> m | [] -> 0

(* ---------- node kinds & plans ---------- *)
type node_kind = Code | Direct | Research | Explore | Human_gate | Human_actor

let node_kind_of_string = function
  | "code" -> Some Code
  | "direct" -> Some Direct
  | "research" -> Some Research
  | "explore" -> Some Explore
  | "human-gate" -> Some Human_gate
  | "human-actor" -> Some Human_actor
  | _ -> None

let node_kind_to_string = function
  | Code -> "code"
  | Direct -> "direct"
  | Research -> "research"
  | Explore -> "explore"
  | Human_gate -> "human-gate"
  | Human_actor -> "human-actor"

type knobs = { max_cycles : int; grade_required : bool; verify_required : bool; auto_land : bool }

let strip_yaml_comment s =
  match String.index_opt s '#' with
  | Some i -> String.sub s 0 i
  | None -> s

let leading_spaces s =
  let n = String.length s in
  let rec go i = if i < n && (s.[i] = ' ' || s.[i] = '\t') then go (i + 1) else i in
  go 0

let plan_setting knobs name value =
  match name, value with
  | "goal_type", s when valid_slug s -> Some ("goal_type",knobs)
  | "max_cycles", s ->
      Option.bind (int_of_string_opt s) (fun n ->
        if n < 0 then None else Some (name,{knobs with max_cycles=n}))
  | "grade.required", ("true" | "false") ->
      Some (name,{knobs with grade_required=value="true"})
  | "verify.required", ("true" | "false") ->
      Some (name,{knobs with verify_required=value="true"})
  | "verify", ("optional" | "none" | "required") ->
      Some ("verify.required",{knobs with verify_required=value="required"})
  | "land", ("manual" | "auto") -> Some (name,{knobs with auto_land=value="auto"})
  | _ -> None

let strict_plan_line line =
  let rec scan i =
    if i = String.length line then line
    else if line.[i] = '#' && (i = 0 || List.mem line.[i-1] [' ';'\t'])
    then String.sub line 0 i else scan (i+1) in
  scan 0

let mapping_line line =
  let n = String.length line in
  match String.index_opt line ':' with
  | Some i -> i + 1 = n || line.[i+1] = ' '
  | None -> false

let decode_plan ~strict text =
  let defaults = {max_cycles=1;grade_required=true;verify_required=true;auto_land=true} in
  let invalid = Error ["untrusted_policy: plan"] in
  let rec loop knobs parent seen = function
    | [] -> if strict && (seen = [] || parent <> "") then invalid else Ok knobs
    | line :: rest ->
        let nested = leading_spaces line > 0 in
        let section = if nested then parent else "" in
        let skip () = if strict then invalid else loop knobs section seen rest in
        if strict && not (mapping_line line) then invalid else
        match String.split_on_char ':' line |> List.map String.trim with
        | ("stages" | "edges") :: _ -> invalid
        | [("grade" | "verify") as key; ""] when not nested && (not strict || parent = "") ->
            loop knobs key seen rest
        | [key;value] when not strict || nested = (parent <> "") ->
            let name = if nested && parent <> "" then parent ^ "." ^ key else key in
            (match plan_setting knobs name value with
             | None -> skip ()
             | Some (canonical,next) ->
                 if strict && List.mem canonical seen then invalid
                 else loop next (if strict then "" else section) (canonical::seen) rest)
        | _ -> skip () in
  let text = if strict then Str.global_replace (Str.regexp_string "\r\n") "\n" text else text in
  let printable c = c = '\n' || (c >= ' ' && c <> '\127') in
  if strict && not (String.is_valid_utf_8 text && String.for_all printable text) then invalid else
  String.split_on_char '\n' text |> List.map (if strict then strict_plan_line else strip_yaml_comment)
  |> List.filter (fun s -> String.trim s <> "") |> loop defaults "" []

let plan_knobs_from_text text =
  match decode_plan ~strict:false text with
  | Ok knobs -> knobs
  | Error _ -> err Names.e_invalid_plan (`Assoc []) "Plan contains stages:/edges: keys; plans carry knobs only." 1

let approved_knobs = decode_plan ~strict:true

let load_plan_file path =
  let full = Filename.concat (current_root ()) path in
  if not (Sys.file_exists full) then
    err Names.e_invalid_plan (`Assoc [("plan", json_str path)]) ("Plan file missing: " ^ path) 1;
  plan_knobs_from_text (read_file_or full "")

let quest_knobs quest_type = load_plan_file ("plans/" ^ quest_type ^ ".yaml")

let plan_path ~quest_type ~node_type =
  if node_type = "default" || node_type = "" then "plans/" ^ quest_type ^ ".yaml"
  else "plans/node-" ^ node_type ^ ".yaml"

let effective_knobs ~quest_type ~node_type =
  load_plan_file (plan_path ~quest_type ~node_type)

(* ---------- ledger fold ---------- *)
type node_state = {
  mutable st : string;
  mutable cycle : int;
  mutable bound : string option;
  mutable has_bound : bool;
  mutable grade_ok : bool;
  mutable verify_ok : bool;
  mutable blocked_reason : string;
  mutable blocked_checkpoint : string option;
  mutable blocked_since : string;
  mutable blocked_by_cycle_cap : bool;
  mutable cycle_cap_resumes : int;
  mutable last_commit : string option;
  mutable node_type : string;
  mutable node_kind : node_kind;
  mutable approved_decider : string option;
  mutable approved_reason : string;
  mutable explore_target : string option;
  mutable explore_max_iterations : int option;
  mutable explore_iterations : int;
  mutable explore_outcome : string option;
}

let fresh_state () = {
  st = "todo"; cycle = 1; bound = None; has_bound = false;
  grade_ok = false; verify_ok = false;
  blocked_reason = ""; blocked_checkpoint = None; blocked_since = "";
  blocked_by_cycle_cap = false; cycle_cap_resumes = 0;
  last_commit = None; node_type = "default"; node_kind = Code;
  approved_decider = None; approved_reason = "";
  explore_target = None; explore_max_iterations = None;
  explore_iterations = 0; explore_outcome = None;
}

let effective_cycle_cap ~base_cap ~cap_resumes =
  if base_cap <= 0 then base_cap
  else
    let rec loop cap n =
      if n <= 0 then cap
      else if cap > max_int / 2 then max_int
      else loop (cap * 2) (n - 1) in
    loop base_cap cap_resumes

let next_cycle_cap ~base_cap ~cap_resumes =
  effective_cycle_cap ~base_cap ~cap_resumes:(cap_resumes + 1)

let cap_info_of_base ~base_cap (s : node_state) =
  let eff_cap = effective_cycle_cap ~base_cap ~cap_resumes:s.cycle_cap_resumes in
  let next_esc =
    if eff_cap <= 0 || s.st = "landed" || s.st = "deleted" then None
    else if s.st = "blocked" && s.blocked_by_cycle_cap then
      Some (next_cycle_cap ~base_cap ~cap_resumes:s.cycle_cap_resumes)
    else Some eff_cap in
  (base_cap, eff_cap, next_esc)

let effective_knobs_opt ~quest_type ~node_type =
  let path =
    if node_type = "default" || node_type = "" then "plans/" ^ quest_type ^ ".yaml"
    else "plans/node-" ^ node_type ^ ".yaml" in
  let full = Filename.concat (current_root ()) path in
  if Sys.file_exists full then Some (plan_knobs_from_text (read_file_or full ""))
  else None

let node_cap_info ~quest_type (s : node_state) =
  match effective_knobs_opt ~quest_type ~node_type:s.node_type with
  | Some knobs -> Some (cap_info_of_base ~base_cap:knobs.max_cycles s)
  | None -> None

let get_opt = Util.get_str_opt

let fold_edge = function
  | "submit" -> "handoff" | "review" -> "grade" | "check" -> "verify"
  | e -> e

let fold_state_name = function "submitted" -> "handed_off" | s -> s

let fold_type_key j new_key old_key default =
  match get_opt j new_key with
  | Some v -> v
  | None -> get_str j old_key default

let starts_with s p =
  let n = String.length p in
  String.length s >= n && String.sub s 0 n = p

let canon_node_id e =
  if starts_with e "exp-" && not (String.contains e ':') then
    "node-" ^ String.sub e 4 (String.length e - 4)
  else e

let legacy_node_id e =
  if starts_with e "node-" then "exp-" ^ String.sub e 5 (String.length e - 5)
  else e

let fold_ledger text =
  let s = fresh_state () in
  let quest_type = ref "default" in
  let depends_on = ref [] in
  String.split_on_char '\n' text |> List.iter (fun ln ->
    let ln = String.trim ln in
    if ln <> "" then
      try
        let j = Yojson.Safe.from_string ln in
        let edge = fold_edge (get_str j "edge" "") in
        let to_ = fold_state_name (get_str j "to" "") in
        let cyc = get_int j "cycle" s.cycle in
        if edge = "create" || edge = "dep" then begin
          if edge = "create" then begin
            s.node_type <- fold_type_key j "node_type" "exp_type"
              (fold_type_key j "goal_type" "graph_type"
                 (get_str j "quest_type" "default"));
            quest_type := fold_type_key j "goal_type" "graph_type"
              (get_str j "quest_type" !quest_type);
            s.node_kind <- (match get_opt j "node_kind" with
              | Some k -> (match node_kind_of_string k with Some nk -> nk | None -> Code)
              | None -> if !quest_type = "direct" || s.node_type = "direct" then Direct else Code);
            s.explore_target <- get_opt j "target";
            s.explore_max_iterations <- (match Yojson.Safe.Util.member "max_iterations" j with
              | `Int n -> Some n
              | _ -> None)
          end;
          (try match Yojson.Safe.Util.member "depends_on" j with
             | `List xs -> depends_on := List.map (function `String x -> canon_node_id x | _ -> "") xs
             | _ -> ()
           with Yojson.Safe.Util.Type_error _ -> ())
        end;
        let prev_st = s.st in
        if to_ <> "" then s.st <- to_;
        s.cycle <- cyc;
        if edge <> "resume" then
          (match get_opt j "commit" with Some c -> s.last_commit <- Some c; s.bound <- Some c; s.has_bound <- true | None -> ());
        if edge = "iterate" then s.explore_iterations <- s.explore_iterations + 1;
        if edge = "handoff" then begin
          s.grade_ok <- false; s.verify_ok <- false;
          (match get_opt j "outcome" with Some o -> s.explore_outcome <- Some o | None -> ())
        end;
        if edge = "grade" && get_str j "verdict" "" = "ship" then s.grade_ok <- true;
        if edge = "verify" && get_str j "verdict" "" = "pass" then s.verify_ok <- true;
        if edge = "grade" && get_str j "verify_verdict" "" = "pass" then s.verify_ok <- true;
        if edge = "grade" && get_str j "verify_verdict" "" = "fail" then begin
          s.grade_ok <- false; s.verify_ok <- false
        end;
        if (edge = "grade" && get_str j "verdict" "" = "needs_fix") ||
           (edge = "verify" && get_str j "verdict" "" = "fail") then begin
          s.grade_ok <- false; s.verify_ok <- false
        end;
        if edge = "resume" then begin
          if prev_st = "blocked" && s.blocked_by_cycle_cap
             && get_str j "decider" "" = decider_to_string Human then
            s.cycle_cap_resumes <- s.cycle_cap_resumes + 1;
          s.blocked_by_cycle_cap <- false;
          s.bound <- None; s.has_bound <- false; s.grade_ok <- false; s.verify_ok <- false
        end;
        if edge = "approve" && to_ = "landed" then begin
          s.approved_decider <- get_opt j "decider";
          s.approved_reason <- get_str j "reason" ""
        end;
        if to_ = "blocked" && edge <> "dep" then begin
          s.blocked_reason <- get_str j "reason" "";
          s.blocked_checkpoint <- get_opt j "checkpoint";
          s.blocked_since <- get_str j "ts" "";
          s.blocked_by_cycle_cap <-
            (match get_opt j "block_kind" with
             | Some "cycle_cap" -> true
             | Some _ -> false
             | None -> edge = "grade")
        end else if to_ <> "" && to_ <> "blocked" then
          s.blocked_by_cycle_cap <- false
      with Yojson.Json_error _ | Yojson.Safe.Util.Type_error _ ->
        err Names.e_invalid_plan (`Assoc []) "Malformed ledger line." 1
  );
  (s, !quest_type, !depends_on)

let quest_dir q = Layout.quest_dir q
let node_dir q e = Layout.quest_dir q ^ "/" ^ Layout.nodes_dir ^ "/" ^ canon_node_id e
let quest_json_path quest = quest_dir quest ^ "/" ^ Layout.quest_json_file

(* ---------- SQLite session handle & repo scoping ---------- *)

let db_handle : (string * Sqlite3.db) option ref = ref None
let version_ahead_cache : (int * string option) option ref = ref None

let close_cached_db () =
  match !db_handle with
  | None -> ()
  | Some (_, db) ->
      db_handle := None;
      ignore (Sqlite3.db_close db)

let () =
  at_exit close_cached_db;
  Gitx.root_change_hook := (fun () -> version_ahead_cache := None)

let open_cached_db () =
  let p = Db.resolve_path () in
  match !db_handle with
  | Some (cached_p, db) when cached_p = p -> db
  | _ ->
      close_cached_db ();
      let db = Db.open_db ~path:p () in
      db_handle := Some (p, db);
      db

let open_cached_db_if_exists () =
  let p = Db.resolve_path () in
  match !db_handle with
  | Some (cached_p, db) when cached_p = p -> Some db
  | _ ->
      if p <> ":memory:" && not (Sys.file_exists p) then None
      else Some (open_cached_db ())

let canon_path p = try Unix.realpath p with Unix.Unix_error _ -> p

let current_main_root () =
  match git_common_dir () with
  | Some gd ->
      let c = canon_path gd in
      if Filename.basename c = ".git" then canon_path (Filename.dirname c) else c
  | None -> canon_path (current_root ())

let wrap_db_exn f =
  try f ()
  with
  | Db.Error (code, json) -> raise (Verdict (code, json))
  | Sqlite3.Error m ->
      err Names.e_db_error (`Assoc [ ("detail", json_str m) ]) ("SQLite error: " ^ m) 1

let with_repo_read ~default f =
  wrap_db_exn (fun () ->
      match open_cached_db_if_exists () with
      | None -> default
      | Some db ->
          let root = current_main_root () in
          (match Repo_store.resolve_repo_id_for_read_in db root with
           | None -> default
           | Some repo_id -> f db repo_id))

let with_repo_write f =
  !Gitx.write_guard ();
  wrap_db_exn (fun () ->
      let db = open_cached_db () in
      let root = current_main_root () in
      let repo_id = Repo_store.resolve_repo_id_for_write_in db root in
      version_ahead_cache := None;
      f db repo_id)

let with_common_dir f =
  match git_common_dir () with
  | Some gd -> f (canon_path gd)
  | None -> ()

let bump_statusline ~quest ~seq =
  with_common_dir (fun gd -> Store_db.bump_statusline_stamp ~git_common_dir:gd ~quest ~seq)

let set_active_hint ~quest =
  with_common_dir (fun gd -> Store_db.write_active_hint ~git_common_dir:gd ~quest)

let clear_active_hint ~quest =
  with_common_dir (fun gd -> Store_db.clear_active_hint_if_matches ~git_common_dir:gd ~quest)

(* ---------- SQLite-backed quest & node queries ---------- *)

let list_quests () =
  with_repo_read ~default:[] (fun db repo_id ->
      Store_db.list_quests_in db ~repo_id ()
      |> List.map (fun (q : Store_db.quest_row) -> q.q_slug))

let list_active_quests () =
  with_repo_read ~default:[] (fun db repo_id ->
      Store_db.list_quests_in db ~repo_id ~status:"active" ()
      |> List.map (fun (q : Store_db.quest_row) -> q.q_slug))

let list_nodes q =
  with_repo_read ~default:[] (fun db repo_id ->
      Store_db.list_nodes_in db ~repo_id ~quest:q
      |> List.map (fun (n : Store_db.node_row) -> n.n_node))

let read_quest_ledger_text q =
  with_repo_read ~default:"" (fun db repo_id ->
      Store_db.read_quest_events_in db ~repo_id ~quest:q
      |> Store_db.events_to_ledger_text)

let read_node_ledger_text q e =
  let e = canon_node_id e in
  with_repo_read ~default:"" (fun db repo_id ->
      Store_db.read_node_events_in db ~repo_id ~quest:q ~node:e
      |> Store_db.events_to_ledger_text)

let newest_bp3_version () =
  with_repo_read ~default:None (fun db repo_id ->
      Store_db.read_all_bp3_versions_in db ~repo_id
      |> List.fold_left
           (fun acc v ->
             match acc with
             | Some cur when version_cmp (parse_version cur) (parse_version v) >= 0 -> acc
             | _ -> Some v)
           None)

let version_ahead () =
  match !version_ahead_cache with
  | Some (epoch, cached) when epoch = !cache_epoch -> cached
  | _ ->
      let v =
        match newest_bp3_version () with
        | Some v when version_cmp (parse_version v) (parse_version bp3_version) > 0 -> Some v
        | _ -> None
      in
      version_ahead_cache := Some (!cache_epoch, v);
      v

let warnings_of id is_write =
  (if is_write && id.incomplete then ["W_IDENTITY_UNKNOWN"] else [])
  @ (match version_ahead () with Some _ -> ["W_VERSION_AHEAD"] | None -> [])

let fold_node q e =
  let e = canon_node_id e in
  with_repo_read ~default:None (fun db repo_id ->
      match Store_db.get_node_in db ~repo_id ~quest:q ~node:e with
      | None -> None
      | Some nrow ->
          let text =
            Store_db.read_node_events_in db ~repo_id ~quest:q ~node:e
            |> Store_db.events_to_ledger_text
          in
          let (s, _, _) = fold_ledger text in
          Some (nrow, s, text))

let fold_quest q =
  with_repo_read ~default:None (fun db repo_id ->
      match Store_db.get_quest_in db ~repo_id ~slug:q with
      | None -> None
      | Some qrow ->
          let text =
            Store_db.read_quest_events_in db ~repo_id ~quest:q
            |> Store_db.events_to_ledger_text
          in
          let (s, qt, deps) = fold_ledger text in
          let eff_qt = if qt = "default" && qrow.q_goal_type <> "" then qrow.q_goal_type else qt in
          let eff_deps = if deps = [] then qrow.q_depends_on else deps in
          Some (qrow, s, eff_qt, eff_deps, text))

let legal_edges_for kind st =
  match st with
  | "landed" | "deleted" -> []
  | "blocked" -> ["resume"; "delete"]
  | _ ->
      (match kind with
       | Human_gate | Human_actor -> if st = "todo" then ["approve"; "block"; "delete"] else []
       | Explore -> if st = "todo" then ["iterate"; "handoff"; "block"; "delete"] else []
       | Direct | Research -> if st = "todo" then ["handoff"; "block"; "delete"] else []
       | Code ->
           (match st with
            | "todo" -> ["handoff"; "block"; "delete"]
            | "handed_off" -> ["grade"; "block"; "delete"]
            | "approved" -> ["land"; "block"; "delete"]
            | _ -> []))

let legal_edges st = legal_edges_for Code st

let default_protected_files =
  [ "scripts/receipt"; "scripts/red-first" ]

let protected_files_for ~quest ~node:_ =
  default_protected_files @ [ quest_json_path quest ]

let protected_violations ~quest ~node ~allow_protected changed_paths =
  if allow_protected then []
  else
    let locked = protected_files_for ~quest ~node in
    List.filter (fun p -> List.mem p locked) changed_paths
    |> List.sort_uniq String.compare

let doc_only_violations ~quest:_ ~self_node:_ ~node_state_of:_ ~allow_protected:_ changed_paths =
  let non_docs =
    List.filter (fun p -> not (starts_with p "docs/")) changed_paths
    |> List.sort_uniq String.compare in
  if non_docs <> [] then Error (Names.e_doc_only_node, non_docs)
  else Ok ()

let ledger_line ~edge ~from ~to_ ~cycle ~commit ~verdict ~reason ~id
    ?checkpoint ?extra () =
  let base = [
    ("ts", json_str (now_ts ()));
    ("edge", json_str edge);
    ("from", json_str from);
    ("to", json_str to_);
    ("cycle", `Int cycle);
    ("commit", (match commit with Some c -> json_str c | None -> `Null));
    ("verdict", (match verdict with Some v -> json_str v | None -> `Null));
    ("reason", json_str reason);
    ("harness", json_str id.harness);
    ("model", json_str id.model);
    ("bp3_version", json_str bp3_version);
  ] in
  let base = match id.run_id with Some r -> base @ [("run_id", json_str r)] | None -> base in
  let base = match checkpoint with Some c -> base @ [("checkpoint", json_str c)] | None -> base in
  let base = base @ (match extra with Some xs -> xs | None -> []) in
  Yojson.Safe.to_string (`Assoc base)

let mk_event ~edge ~from ~to_ ~cycle ~commit ~verdict ~reason ~id ?checkpoint ?(extra = []) () =
  {
    Store_db.ne_ts = now_ts ();
    ne_edge = edge;
    ne_from_st = from;
    ne_to_st = to_;
    ne_cycle = cycle;
    ne_commit_sha = commit;
    ne_verdict = verdict;
    ne_reason = reason;
    ne_harness = id.harness;
    ne_model = id.model;
    ne_decider = decider_to_string id.decider;
    ne_bp3_version = bp3_version;
    ne_run_id = Option.value ~default:"" id.run_id;
    ne_checkpoint = checkpoint;
    ne_extra = extra;
  }

(* ---------- SQLite-backed quest & node writes ---------- *)

let with_commit_opt commit (ev : Store_db.new_event) =
  match commit with
  | Some _ as c -> { ev with Store_db.ne_commit_sha = c }
  | None -> ev

let create_quest ~slug ?map_slug ?commit ~goal_type ~depends_on ~event () =
  let event = with_commit_opt commit event in
  let ts = event.Store_db.ne_ts in
  let qrow =
    with_repo_write (fun db repo_id ->
        unwrap_cli_result
          (Store_db.create_quest_in db ~repo_id ~slug ?map_slug ~goal_type ~depends_on ~ts ~event ()))
  in
  set_active_hint ~quest:slug;
  bump_statusline ~quest:slug ~seq:1;
  qrow

let create_quest_with_nodes ~slug ?map_slug ?commit ~goal_type ~depends_on ~quest_event ~nodes () =
  let quest_event = with_commit_opt commit quest_event in
  let ts = quest_event.Store_db.ne_ts in
  let res =
    with_repo_write (fun db repo_id ->
        unwrap_cli_result
          (Store_db.create_quest_with_nodes_in db ~repo_id ~slug ?map_slug ~goal_type ~depends_on
             ~ts ~quest_event ~nodes ()))
  in
  set_active_hint ~quest:slug;
  bump_statusline ~quest:slug ~seq:1;
  res

(* ---------- Quest-base preflight file existence (explicit git -C root) ---------- *)

let resolve_commit_in ~root ref_ =
  let s = String.trim ref_ in
  if s = "" then None
  else
    match Gitx.resolve_commit_fast ~root s with
    | `Resolved opt -> opt
    | `Fallback ->
        let out, code =
          run_capture [ "git"; "-C"; root; "rev-parse"; "--verify"; "-q"; s ^ "^{commit}" ]
        in
        if code = 0 && out <> "" then Some out else None

let quest_intro_commit ~root ~quest =
  let out, code =
    run_capture
      [
        "git"; "-C"; root; "log"; "--diff-filter=A"; "--format=%H"; "--reverse"; "--";
        quest_json_path quest;
      ]
  in
  if code <> 0 || out = "" then None
  else
    String.split_on_char '\n' out
    |> List.find_map (fun ln ->
         let s = String.trim ln in
         if s = "" then None else Some s)

let read_quest_create_commit ~root ~quest =
  try
    match open_cached_db_if_exists () with
    | None -> None
    | Some db ->
        let main_root = Repo_store.resolve_main_root root in
        (match Repo_store.resolve_repo_id_for_read_in db main_root with
         | None -> None
         | Some repo_id ->
             Store_db.read_quest_events_in db ~repo_id ~quest
             |> List.find_map (fun (ev : Store_db.ledger_event) ->
                  if ev.ev_edge = "create" then ev.ev_commit_sha else None))
  with Db.Error _ | Sqlite3.Error _ -> None

let unique_verified_shas ~root candidates =
  let add acc opt =
    match opt with
    | None -> acc
    | Some raw ->
        (match resolve_commit_in ~root raw with
         | Some sha when not (List.mem sha acc) -> sha :: acc
         | _ -> acc)
  in
  List.rev (List.fold_left add [] candidates)

let git_blob_exists_in ~root ~sha ~rel =
  let out, code =
    run_capture [ "git"; "-C"; root; "cat-file"; "-t"; sha ^ ":" ^ rel ]
  in
  code = 0 && out = "blob"

(* Shared closure builder for Chapter.repo_ctx.rc_file_exists across
   Main.do_q_check and Red_ink_io.validate_quest_copy. Expects [rel] to be
   normalized once by Chapter.strip_dot_slash. *)
let file_exists_for_quest ~root ~quest =
  let base_shas =
    lazy
      (unique_verified_shas ~root
         [
           read_quest_create_commit ~root ~quest;
           quest_intro_commit ~root ~quest;
         ])
  in
  fun rel ->
    let full = Filename.concat root rel in
    let live_regular =
      try Sys.file_exists full && not (Sys.is_directory full)
      with Sys_error _ -> false
    in
    live_regular
    || List.exists
         (fun sha -> git_blob_exists_in ~root ~sha ~rel)
         (Lazy.force base_shas)

let cancel_quest ~slug ~event =
  let qrow =
    with_repo_write (fun db repo_id ->
        unwrap_cli_result
          (Store_db.update_quest_status_in db ~repo_id ~slug ~status:"canceled" ~event ()))
  in
  clear_active_hint ~quest:slug;
  bump_statusline ~quest:slug ~seq:0;
  qrow

let cli_error_of_db_error code json =
  let err_obj = Util.member "error" json in
  let err_code = Util.get_str err_obj "code" Names.e_db_error in
  let facts =
    match Util.member "facts" err_obj with
    | `Null -> `Assoc []
    | f -> f
  in
  let guidance = Util.get_str err_obj "guidance" "SQLite error" in
  cli_error err_code facts guidance code

let with_repo_write_r f =
  try
    !Gitx.write_guard ();
    let db = open_cached_db () in
    let root = current_main_root () in
    let repo_id = Repo_store.resolve_repo_id_for_write_in db root in
    version_ahead_cache := None;
    f db repo_id
  with
  | Verdict (code, json) -> cli_error_of_db_error code json
  | Db.Error (code, json) -> cli_error_of_db_error code json
  | Sqlite3.Error m ->
      cli_error Names.e_db_error (`Assoc [ ("detail", json_str m) ]) ("SQLite error: " ^ m) 1

let check_write_ready_r () =
  with_repo_write_r (fun db repo_id ->
      Db.with_tx_immediate db (fun db ->
          Db.exec_params db
            "UPDATE repos SET last_seen_at = last_seen_at WHERE repo_id = ?;"
            [ Sqlite3.Data.INT (Int64.of_int repo_id) ]);
      close_cached_db ();
      Ok ())

let promote_quest_r ~slug ~landed_at ?release_tag ~event () =
  with_repo_write_r (fun db repo_id ->
      let res =
        Store_db.update_quest_status_in db ~repo_id ~slug ~status:"landed" ~landed_at ?release_tag
          ~event ()
      in
      (match res with
       | Ok _ ->
           clear_active_hint ~quest:slug;
           bump_statusline ~quest:slug ~seq:0
       | Error _ -> ());
      res)

let create_node ~quest ~node ~kind ~lane ~depends_on ~event =
  let node = canon_node_id node in
  let ts = event.Store_db.ne_ts in
  let row =
    with_repo_write (fun db repo_id ->
        unwrap_cli_result
          (Store_db.create_node_in db ~repo_id ~quest ~node ~kind ~lane ~depends_on ~ts ~event))
  in
  bump_statusline ~quest ~seq:row.n_seq;
  row

(* Grade attempts share the handed-off revision. A reservation invalidates
   the previous binding before any filesystem work starts. *)
type preparation = Idle | Reserved of int | Prepared of int * Yojson.Safe.t
type review_state = {
  review_cycle : int;
  next_attempt : int;
  preparation : preparation;
  bindings : Yojson.Safe.t list; (* newest first, including superseded launches *)
}

let grade_run_id ~node ~cycle ~attempt =
  Printf.sprintf "grade-%s-c%d-a%d" node cycle attempt

let review_state events =
  let initial = { review_cycle=1; next_attempt=1; preparation=Idle; bindings=[] } in
  let step s (ev:Store_db.ledger_event) =
    let s = if ev.ev_cycle = s.review_cycle then s
      else { s with review_cycle=ev.ev_cycle; next_attempt=1; preparation=Idle } in
    let j = Store_db.event_to_json ev in
    let attempt = get_int j "attempt" 0 in
    match fold_edge ev.ev_edge, s.preparation with
    | "reserve_grade", _ ->
        { s with next_attempt=attempt+1; preparation=Reserved attempt }
    | "prepare_grade", Reserved n when n = attempt ->
        let binding = member "binding" j in
        { s with preparation=Prepared (n,binding); bindings=binding :: s.bindings }
    | ("handoff" | "resume" | "grade" | "block" | "delete" | "prepare_grade"), _ ->
        { s with preparation=Idle }
    | _ -> s
  in
  List.fold_left step initial events

type review_step = Reserve | Prepare of Yojson.Safe.t

let append_attempt_in db ~(row:Store_db.node_row) ~id ~attempt step =
  let node = row.n_node and cycle = row.n_cycle in
  let edge, fields = match step with
    | Reserve -> "reserve_grade", []
    | Prepare binding -> "prepare_grade", ["binding", binding] in
  let review_guard (cur:Store_db.node_row) events =
    let s = review_state events in
    let run_id = grade_run_id ~node ~cycle ~attempt in
    let valid = match step with
      | Reserve -> attempt = s.next_attempt
      | Prepare binding ->
          s.preparation = Reserved attempt &&
          get_str binding "run_id" "" = run_id &&
          get_int binding "attempt" 0 = attempt &&
          get_int binding "cycle" 0 = cycle &&
          get_str binding "quest" "" = row.n_quest &&
          get_str binding "node" "" = node &&
          get_opt binding "commit" = cur.n_last_commit in
    if valid && cur.n_cycle = cycle && cur.n_last_commit <> None then Ok ()
    else cli_error Names.e_stale_world
      (`Assoc ["reason", `String "attempt"; "expected_attempt", `Int s.next_attempt])
      "Re-read the current review and next attempt." 1 in
  let event = mk_event ~edge ~from:"handed_off" ~to_:"handed_off" ~cycle
    ~commit:None ~verdict:None ~reason:edge ~id ~extra:(("attempt", `Int attempt)::fields) () in
  Store_db.append_node_event_in db ~repo_id:row.n_repo_id ~quest:row.n_quest ~node
    ~expect_seq:row.n_seq ~next_state:"handed_off" ~next_cycle:cycle ~review_guard ~event ()

let append_node_event ~quest ~node ~expect_seq ~next_state ~next_cycle ?next_last_commit ~event () =
  let node = canon_node_id node in
  let row =
    with_repo_write (fun db repo_id ->
        unwrap_cli_result
          (Store_db.append_node_event_in db ~repo_id ~quest ~node ~expect_seq ~next_state ~next_cycle
             ?next_last_commit ~event ()))
  in
  bump_statusline ~quest ~seq:row.n_seq;
  row

let update_node_deps ~quest ~node ~expect_seq ~depends_on ~event =
  let node = canon_node_id node in
  let row =
    with_repo_write (fun db repo_id ->
        unwrap_cli_result
          (Store_db.update_node_deps_in db ~repo_id ~quest ~node ~expect_seq ~depends_on ~event))
  in
  bump_statusline ~quest ~seq:row.n_seq;
  row

(* Append a raw JSON event line (used by fail-open Hooks.append_event) without changing node state/cycle. *)
let append_node_event_line quest node line =
  let node = canon_node_id node in
  match fold_node quest node with
  | None -> false
  | Some (nrow, _, _) -> (
      match Store_db.new_event_of_ledger_line line with
      | Error _ -> false
      | Ok raw_ev ->
          let ev = { raw_ev with ne_cycle = nrow.n_cycle } in
          ignore
            (append_node_event ~quest ~node ~expect_seq:nrow.n_seq ~next_state:nrow.n_state
               ~next_cycle:nrow.n_cycle ~event:ev ());
          true)

(* ---------- metrics & commit_changes_cache doors ---------- *)

let read_metrics q node =
  let node = canon_node_id node in
  with_repo_read ~default:[] (fun db repo_id ->
      Store_db.read_metrics_in db ~repo_id ~quest:q ~node)

let insert_metrics q node rows =
  let node = canon_node_id node in
  with_repo_write (fun db repo_id ->
      Store_db.insert_metrics_in db ~repo_id ~quest:q ~node rows)

let replace_grade_metrics q node ~cycles rows =
  let node = canon_node_id node in
  with_repo_write (fun db repo_id ->
      Store_db.replace_grade_metrics_in db ~repo_id ~quest:q ~node ~cycles rows)

let commit_changes_cached sha ~compute =
  try
    match open_cached_db_if_exists () with
    | None -> compute ()
    | Some db ->
        let root = current_main_root () in
        (match Repo_store.resolve_repo_id_for_read_in db root with
         | None -> compute ()
         | Some repo_id ->
             Store_db.get_or_compute_commit_changes_in db ~repo_id ~commit_sha:sha ~compute)
  with Db.Error _ | Sqlite3.Error _ -> compute ()

let make_checkpoint () =
  let idx = tmp_path "ckpt-index" in
  let env = ["GIT_INDEX_FILE=" ^ idx] in
  let head = head_sha () in
  ignore (run_status ~env (git ["read-tree"; head]));
  ignore (run_status ~env (git ["add"; "-A"]));
  let tree, _ = git_out ~env ["write-tree"] in
  let ckpt, _ = git_out ~input:"bp3 checkpoint" ["commit-tree"; tree; "-p"; head] in
  (try Unix.unlink idx with Unix.Unix_error _ -> ());
  ckpt

(* Clean-slate dependency satisfaction:
   1. If [dep] exists in SQLite: false when canceled/deleted; true when landed
      or all its nodes are landed/deleted.
   2. Otherwise (historical pre-cutover quest): true if committed docs/quests/<dep>/quest.json
      carries "status": "landed". *)
let dep_satisfied dep =
  match fold_quest dep with
  | Some (qrow, qs, _, _, _) ->
      if qrow.q_status = "canceled" || qs.st = "deleted" then false
      else if qrow.q_status = "landed" then true
      else
        let nodes = list_nodes dep in
        nodes <> [] && List.for_all (fun e ->
          match fold_node dep e with Some (_, s, _) -> s.st = "landed" || s.st = "deleted" | None -> false) nodes
  | None ->
      let qj_abs = Filename.concat (current_root ()) (quest_json_path dep) in
      if Sys.file_exists qj_abs && not (Sys.is_directory qj_abs) then
        let raw = read_file_or qj_abs "" in
        try
          match Yojson.Safe.from_string raw with
          | `Assoc fs -> List.assoc_opt "status" fs = Some (`String "landed")
          | _ -> false
        with Yojson.Json_error _ -> false
      else false

let missing_ancestors ~is_ancestor ~fold_dep deps commit =
  List.filter_map (fun d ->
    match fold_dep d with
    | Some (st, Some dep_sha) when st = "landed" ->
        if is_ancestor dep_sha commit then None else Some (d, dep_sha)
    | _ -> None) deps

(* ---------- schedule and timing (mvp.3) ---------- *)
let days_from_civil y m d =
  let y = if m <= 2 then y - 1 else y in
  let era = (if y >= 0 then y else y - 399) / 400 in
  let yoe = y - era * 400 in
  let mp = if m > 2 then m - 3 else m + 9 in
  let doy = (153 * mp + 2) / 5 + d - 1 in
  let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy in
  era * 146097 + doe - 719468

let ts_epoch s =
  try
    if String.length s <> 20 || s.[4] <> '-' || s.[7] <> '-' || s.[10] <> 'T'
       || s.[13] <> ':' || s.[16] <> ':' || s.[19] <> 'Z' then None
    else
      let num a b = int_of_string (String.sub s a b) in
      let days = days_from_civil (num 0 4) (num 5 2) (num 8 2) in
      Some (days * 86400 + (num 11 2) * 3600 + (num 14 2) * 60 + (num 17 2))
  with Failure _ | Invalid_argument _ -> None

let deps_of_text text = let (_, _, deps) = fold_ledger text in deps

type skip_verify_audit = {
  sva_map : string;
  sva_reason : string;
  sva_auth : string;
}

let skip_verify_audit_of_json j : skip_verify_audit option =
  if get_opt j "full_suite_verify" = Some "skipped" then
    match get_opt j "skip_verify_map", get_opt j "skip_verify_reason", get_opt j "skip_verify_auth" with
    | Some m, Some r, Some a when String.trim m <> "" && String.trim r <> "" && String.trim a <> "" ->
        Some { sva_map = String.trim m; sva_reason = String.trim r; sva_auth = String.trim a }
    | _ -> None
  else None

let skip_verify_json_fields (sv : skip_verify_audit) =
  [
    ("full_suite_verify", json_str "skipped");
    ("skip_verify_map", json_str sv.sva_map);
    ("skip_verify_reason", json_str sv.sva_reason);
    ("skip_verify_auth", json_str sv.sva_auth);
  ]

let pending_handoff_skip_verify ~commit text : skip_verify_audit option =
  String.split_on_char '\n' text
  |> List.fold_left (fun acc raw_ln ->
         let ln = String.trim raw_ln in
         if ln = "" then acc
         else
           try
             let j = Yojson.Safe.from_string ln in
             let edge = fold_edge (get_str j "edge" "") in
             if edge = "handoff" && get_opt j "commit" = Some commit then
               skip_verify_audit_of_json j
             else acc
           with Yojson.Json_error _ | Yojson.Safe.Util.Type_error _ -> acc)
       None

type revision_entry = {
  rev_cycle : int;
  rev_commit : string;
  rev_ts : string;
  rev_reason : string;
  rev_outcome : string option;
  rev_skip_verify : skip_verify_audit option;
}

type grade_entry = {
  gr_cycle : int;
  gr_commit : string option;
  gr_verdict : string;
  gr_mechanical : bool;
  gr_rule_ids : string list;
  gr_ts : string;
  gr_reason : string;
  gr_run_id : string option;
  gr_skip_verify : skip_verify_audit option;
}

type node_history = {
  revisions : revision_entry list;
  grades : grade_entry list;
}

let history_of_text text =
  let get_str_list j k =
    match Yojson.Safe.Util.member k j with
    | `List xs -> List.filter_map (function `String s -> Some s | _ -> None) xs
    | _ -> [] in
  let step ((cur_cycle, rev_revs, rev_grades) as acc) raw_ln =
    let ln = String.trim raw_ln in
    if ln = "" then acc
    else
      try
        let j = Yojson.Safe.from_string ln in
        let edge = fold_edge (get_str j "edge" "") in
        let line_cycle = get_int j "cycle" cur_cycle in
        if edge = "handoff" then
          match get_opt j "commit" with
          | Some c ->
              let entry = {
                rev_cycle = line_cycle;
                rev_commit = c;
                rev_ts = get_str j "ts" "";
                rev_reason = get_str j "reason" "";
                rev_outcome = get_opt j "outcome";
                rev_skip_verify = skip_verify_audit_of_json j;
              } in
              (line_cycle, entry :: rev_revs, rev_grades)
          | None -> (line_cycle, rev_revs, rev_grades)
        else if edge = "grade" then
          match get_opt j "verdict" with
          | Some v ->
              let entry = {
                gr_cycle = cur_cycle;
                gr_commit = get_opt j "commit";
                gr_verdict = v;
                gr_mechanical = (get_opt j "fix_class" = Some "mechanical");
                gr_rule_ids = get_str_list j "rule_ids";
                gr_ts = get_str j "ts" "";
                gr_reason = get_str j "reason" "";
                gr_run_id = get_opt j "run_id";
                gr_skip_verify = skip_verify_audit_of_json j;
              } in
              (line_cycle, rev_revs, entry :: rev_grades)
          | None -> (line_cycle, rev_revs, rev_grades)
        else if edge = "resume" then
          (line_cycle, rev_revs, rev_grades)
        else acc
      with Yojson.Json_error _ | Yojson.Safe.Util.Type_error _ -> acc in
  let (_, rev_revs, rev_grades) =
    String.split_on_char '\n' text |> List.fold_left step (1, [], []) in
  { revisions = List.rev rev_revs; grades = List.rev rev_grades }

type timing = { t_wall : int option; t_wait : int option;
                t_dwell : (string * int) list }

let timing_of_text text =
  let created = ref None and first_handoff = ref None and landed = ref None in
  let dwell : (string, int) Hashtbl.t = Hashtbl.create 8 in
  let order = ref [] in
  let cur = ref "" and since = ref None in
  let add_dwell st secs =
    if not (Hashtbl.mem dwell st) then order := !order @ [st];
    Hashtbl.replace dwell st (Option.value (Hashtbl.find_opt dwell st) ~default:0 + secs) in
  String.split_on_char '\n' text |> List.iter (fun ln ->
    let ln = String.trim ln in
    if ln <> "" then
      try
        let j = Yojson.Safe.from_string ln in
        let edge = fold_edge (get_str j "edge" "") in
        let to_ = fold_state_name (get_str j "to" "") in
        (match ts_epoch (get_str j "ts" "") with
         | None -> ()
         | Some t ->
             if edge = "create" && !created = None then created := Some t;
             if edge = "handoff" && !first_handoff = None then first_handoff := Some t;
             if to_ = "landed" && !landed = None then landed := Some t;
             if to_ <> "" then begin
               (match !since with
                | Some t0 when !cur <> "" -> add_dwell !cur (t - t0)
                | _ -> ());
               cur := to_; since := Some t
             end)
      with Yojson.Json_error _ | Yojson.Safe.Util.Type_error _ -> ());
  let sub a b = match a, b with Some x, Some y -> Some (x - y) | _ -> None in
  { t_wall = sub !landed !first_handoff; t_wait = sub !first_handoff !created;
    t_dwell = List.sort compare
      (List.map (fun st -> (st, Hashtbl.find dwell st)) !order) }

let dep_cycle_through quest start =
  let deps_of n = match List.assoc_opt n quest with Some ds -> ds | None -> [] in
  let rec visit path n =
    if n = start && path <> [] then Some (List.rev (n :: path))
    else if List.mem n path then None
    else List.fold_left (fun acc d ->
      match acc with Some _ -> acc | None -> visit (n :: path) d) None (deps_of n) in
  (match visit [] start with
   | Some (_ :: _ :: _ as cyc) -> Some cyc
   | _ -> None)

type sched_node = { n_id : string; n_state : string; n_deps : string list }

let sched_waves nodes =
  let done0 = List.filter_map (fun n ->
    if n.n_state = "landed" || n.n_state = "deleted" then Some n.n_id else None) nodes in
  let todo = List.filter (fun n -> n.n_state = "todo") nodes in
  let rec loop finished acc =
    let layer = List.filter (fun n ->
      not (List.mem n.n_id finished)
      && List.for_all (fun d -> List.mem d finished) n.n_deps) todo in
    match layer with
    | [] -> List.rev acc
    | _ -> loop (finished @ List.map (fun n -> n.n_id) layer)
             ((List.sort String.compare (List.map (fun n -> n.n_id) layer)) :: acc) in
  loop done0 []

let sched_starved nodes =
  let dependents d =
    List.filter_map (fun n -> if List.mem d n.n_deps then Some n.n_id else None) nodes in
  List.filter_map (fun b ->
    if b.n_state <> "blocked" then None
    else
      let seen = ref [b.n_id] and frontier = ref [b.n_id] in
      while !frontier <> [] do
        let next = List.concat_map dependents !frontier in
        frontier := List.filter (fun x -> not (List.mem x !seen)) next;
        seen := !seen @ !frontier
      done;
      let starved = List.sort String.compare
        (List.filter (fun id ->
           id <> b.n_id
           && (match List.find_opt (fun n -> n.n_id = id) nodes with
               | Some n -> n.n_state = "todo" | None -> false)) !seen) in
      if starved = [] then None else Some (b.n_id, starved)) nodes

(* ---------- icebox reader ---------- *)
type icebox_entry = {
  slug : string; date : string; status : string;
  promoted : string option; title : string; text : string;
}

let parse_icebox_json slug text =
  let fallback = { slug; date = "-"; status = "-"; promoted = None; title = "-"; text } in
  try
    match Yojson.Safe.from_string text with
    | `Assoc fs ->
        let str_or_dash k =
          match List.assoc_opt k fs with
          | Some (`String s) ->
              let t = String.trim s in
              if t = "" then "-" else t
          | _ -> "-" in
        let promoted =
          match List.assoc_opt "promoted" fs with
          | Some (`String s) ->
              let t = String.trim s in
              if t = "" || t = "null" then None else Some t
          | _ -> None in
        { slug;
          date = str_or_dash "date";
          status = str_or_dash "status";
          promoted;
          title = str_or_dash "title";
          text }
    | _ -> fallback
  with Yojson.Json_error _ -> fallback

let parse_icebox_entry slug text = parse_icebox_json slug text

let select_icebox_files files =
  List.filter_map (fun f ->
    if Filename.check_suffix f ".json" then Some (Filename.chop_suffix f ".json", f)
    else None) files
  |> List.sort (fun (a, _) (b, _) -> compare a b)

let list_icebox_entries () =
  let dir = Filename.concat (current_root ()) Layout.icebox_dir in
  if not (Sys.file_exists dir && Sys.is_directory dir) then []
  else
    Sys.readdir dir |> Array.to_list
    |> select_icebox_files
    |> List.map (fun (slug, f) ->
         let text = read_file_or (Filename.concat dir f) "" in
         parse_icebox_entry slug text)

let icebox_matches e terms =
  let hay = String.lowercase_ascii (e.slug ^ "\n" ^ e.text) in
  List.for_all (fun t -> contains_sub hay (String.lowercase_ascii t)) terms

let icebox_entry_json e =
  `Assoc [("slug", json_str e.slug); ("date", json_str e.date);
          ("status", json_str e.status);
          ("promoted", (match e.promoted with Some p -> json_str p | None -> `Null));
          ("title", json_str e.title)]
