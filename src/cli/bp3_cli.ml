(* bp3 q — quest/node FSM CLI. Only writer of quest state.
   Doors and the FSM judge live here; plumbing in Gitx,
   truth in Store, presentation in Render. *)
open Gitx
open Store
open Render
include Cli

let require_reason fl =
  match fl.reason with Some r when r <> "" -> r | _ -> usage "--reason is required"

let reject_fast fl =
  if fl.fast then usage "--fast is only valid on read verbs"

let resolve_q_fmt ?(default_tty = "json") ?(default_pipe = "json")
    ?(allowed = [ "json"; "table"; "tree" ]) fl =
  match
    Db.resolve_format ~default_tty ~default_pipe ~allowed
      ~stdout_is_tty:(Db.stdout_is_tty ()) fl.fmt
  with
  | Ok f -> f
  | Error msg -> usage msg

(* ---------- config door (config.1) ---------- *)
let parse_config_flags ?(stdout_is_tty = Db.stdout_is_tty ()) args =
  let rec loop source fmt_opt args =
    match Db.split_opt_value "--format" args with
    | Some (Error msg) -> usage msg
    | Some (Ok (v, rest)) ->
        if fmt_opt <> None then usage "duplicate flag --format";
        loop source (Some v) rest
    | None -> (
        match args with
        | [] ->
            (match Db.resolve_format ~allowed:[ "json"; "table" ] ~stdout_is_tty fmt_opt with
             | Ok fmt -> (source, fmt)
             | Error msg -> usage msg)
        | "--source" :: rest ->
            if source then usage "duplicate flag --source";
            loop true fmt_opt rest
        | f :: _ when String.length f >= 2 && f.[0] = '-' && f.[1] = '-' ->
            (match String.index_opt f '=' with
             | Some _ -> usage ("unknown flag form: " ^ f)
             | None -> usage ("unknown flag: " ^ f))
        | stray :: _ -> usage ("stray positional: " ^ stray)) in
  loop false None args

let with_warnings ?(extra = []) id is_write fields =
  match warnings_of id is_write @ extra with
  | [] -> `Assoc fields
  | ws -> `Assoc (fields @ [("warnings", `List (List.map json_str ws))])

let illegal_result kind state edge =
  cli_error Names.e_illegal_edge
    (`Assoc [("state", json_str state); ("edge", json_str edge);
             ("legal_edges", `List (List.map json_str (legal_edges_for kind state)))])
    "Pick a legal edge from legal_edges for the current state." 1

let illegal_for kind state edge = unwrap_cli_result (illegal_result kind state edge)
let illegal state edge = illegal_for Code state edge

(* ---------- operations ---------- *)
let check_quest_dep d =
  match Dep_ref.parse d with
  | Ok _ -> ()
  | Error msg -> usage msg

let quest_dep_satisfied dep =
  match Dep_ref.parse dep with
  | Ok (Dep_ref.Cross_repo _) ->
      Quest_map_io.resolve_dep_for_chapter ~root:(current_root ()) dep
      = Dep_ref.Resolved Dep_ref.Target_landed
  | Ok (Dep_ref.Local slug) -> dep_satisfied slug
  | Error _ -> false

(* Omitted --base binds HEAD (matching desk prepare and the current
   approved quest.json/backpack.json/context.json/plans), never
   quest_intro_commit (which points at pre-red-ink framing; Ticket #171). *)
let resolve_create_base_sha fl =
  match fl.base with
  | Some b -> (
      match resolve_commit b with
      | Some sha -> Some sha
      | None -> not_found "base ref" b)
  | None -> resolve_commit "HEAD"

(* Activation and ordinary allocation must never cross. Terminal racers
   queue here before taking desks.lock; activation itself stays nonblocking. *)
let with_membership ~root f =
  unwrap_cli_result (Map_store.with_membership_lock ~root (fun () -> Ok (f ())))

let do_quest_create quest fl id =
  reject_fast fl;
  reject_approve_flags fl;
  reject_skip_verify_flags fl;
  check_creatable quest;
  ignore (unwrap_cli_result (Quest_map_io.terminal_preflight ~root:(current_root ())
    ~quest ~base:fl.base ~request:`Bare));
  let qtype = (match fl.typ with Some t -> t | None -> "default") in
  let _ = quest_knobs qtype in
  if fold_quest quest <> None then
    err Names.e_exists (`Assoc [("quest", json_str quest)]) "Quest already exists." 1;
  let deps = match fl.depends_on with
    | Some s when s <> "" -> String.split_on_char ',' s |> List.map String.trim
    | _ -> [] in
  List.iter check_quest_dep deps;
  let base_sha = resolve_create_base_sha fl in
  let event = mk_event ~edge:"create" ~from:"" ~to_:"proposed" ~cycle:1
    ~commit:base_sha ~verdict:None ~reason:"" ~id
    ~extra:[("goal_type", json_str qtype);
            ("depends_on", `List (List.map json_str deps))] () in
  ignore (create_quest ~slug:quest ?commit:base_sha ~goal_type:qtype ~depends_on:deps ~event ());
  with_warnings id true [("ok", `Bool true); ("quest", json_str quest); ("state", json_str "proposed")]

let prepare_map_start ~quest base =
  match Option.bind base (Util.strip_prefix ~prefix:"map/") with
  | Some slug when valid_slug slug ->
      let record = unwrap_cli_result
          (Quest_map_io.prepare_quest_start ~root:(current_root ()) ~slug ~quest) in
      (fun () -> unwrap_cli_result (record ()))
  | _ -> (fun () -> ())

let seed_terminal ~quest ~qtype ~qdeps ~quest_event ~node_seeds map_slug validate =
  let open Syntax.Result_syntax in
  let ts = quest_event.Store_db.ne_ts in
  let* () = Store.with_repo_write_r (fun db repo_id ->
    Store_db.with_tx_result db (fun db ->
      let* () = validate db repo_id in
      let* _ = Store_db.insert_quest_row_in db ~repo_id ~slug:quest ~map_slug
        ~goal_type:qtype ~depends_on:qdeps ~ts ~event:quest_event () in
      let insert acc (s:Store_db.node_seed) =
        let* () = acc in
        let+ _ = Store_db.insert_node_row_in db ~repo_id ~quest ~node:s.ns_node ~kind:s.ns_kind
          ~lane:s.ns_lane ~depends_on:s.ns_depends_on ~ts ~event:s.ns_event in () in
      List.fold_left insert (Ok ()) node_seeds)) in
  set_active_hint ~quest;
  bump_statusline ~quest ~seq:1;
  Ok ()

let do_quest_create_from_file quest_opt file_path fl id =
  reject_fast fl;
  reject_approve_flags fl;
  reject_skip_verify_flags fl;
  if not (Sys.file_exists file_path) then
    err Names.e_not_found (`Assoc [("file", json_str file_path)])
      ("Spec file not found: " ^ file_path) 1;
  let raw = read_file_or file_path "" in
  let spec = match Quest_spec.parse_string raw with
    | Ok s -> s
    | Error errs ->
        err Names.e_invalid_spec
          (`Assoc [("file", json_str file_path); ("errors", `List (List.map json_str errs))])
          ("Invalid quest.json: " ^ String.concat "; " errs) 1 in
  (match quest_opt with
   | Some q when q <> spec.Quest_spec.quest ->
       let msg = Printf.sprintf "CLI quest %s disagrees with quest.json quest %s" q spec.quest in
       err Names.e_invalid_spec
         (`Assoc [("file", json_str file_path); ("errors", `List [json_str msg])])
         msg 1
   | _ -> ());
  let quest = spec.Quest_spec.quest in
  check_creatable quest;
  let terminal = unwrap_cli_result (Quest_map_io.terminal_preflight ~root:(current_root ())
    ~quest ~base:fl.base ~request:(`Create (raw,fl.typ<>None || fl.depends_on<>None))) in
  let repo_lc =
    match Backpack.load_opt (current_root ()) with
    | Ok (Some cfg) -> Some cfg.Backpack.lifecycle
    | Ok None -> None
    | Error detail ->
        err Names.e_invalid_config
          (`Assoc [("file", json_str Layout.manifest_file); ("detail", json_str detail)])
          ("Invalid " ^ Layout.manifest_file ^ ": " ^ detail) 1 in
  let map_lcs = Brief.enclosing_maps_on_disk ~root:(current_root ()) ~quest in
  let resolved_lc =
    match Quest_spec.resolve_lifecycle ~quest_lc:spec.lifecycle ~map_lcs ~repo_lc with
    | Ok r -> r
    | Error (`Ambiguous ids) ->
        err Names.e_ambiguous_map
          (`Assoc [("quest", json_str quest); ("maps", `List (List.map json_str ids))])
          ("Conflicting lifecycle across enclosing maps (" ^ String.concat ", " ids
           ^ "); set explicit lifecycle in quest.json.") 1 in
  (match Quest_spec.validate_for_lifecycle ~effective_lifecycle:(Option.map fst resolved_lc) spec with
   | Ok () -> ()
   | Error `Missing_lifecycle ->
       err Names.e_lifecycle_missing
         (`Assoc [("quest", json_str quest); ("file", json_str file_path)])
         ("Explicit lifecycle (alpha|beta|prod) is required in quest.json, enclosing map.json, or "
          ^ Layout.manifest_file ^ ".") 1
   | Error (`Invalid errs) ->
       err Names.e_invalid_spec
         (`Assoc [("file", json_str file_path); ("errors", `List (List.map json_str errs))])
         ("Invalid quest.json: " ^ String.concat "; " errs) 1);
  let qtype = match fl.typ with Some t -> t | None -> spec.goal_type in
  ignore (quest_knobs qtype);
  let extra_deps = match fl.depends_on with
    | Some s when s <> "" -> String.split_on_char ',' s |> List.map String.trim
    | _ -> [] in
  let qdeps =
    List.fold_right (fun d acc -> if d = "" || List.mem d acc then acc else d :: acc)
      (spec.depends_on @ extra_deps) [] in
  List.iter check_quest_dep qdeps;
  if terminal=None && fold_quest quest <> None then
    err Names.e_exists (`Assoc [("quest", json_str quest)]) "Quest already exists." 1;
  let spec_nodes = Quest_spec.nodes spec in
  let ordered = match Quest_spec.topo_sort spec_nodes with
    | Ok xs -> xs
    | Error errs ->
        err Names.e_invalid_spec
          (`Assoc [("file", json_str file_path); ("errors", `List (List.map json_str errs))])
          ("Invalid quest.json: " ^ String.concat "; " errs) 1 in
  let base_sha = match terminal with
    | Some start -> Some start.head
    | None -> resolve_create_base_sha fl in
  let record_start =
    if fl.prepare_desk && terminal = None then prepare_map_start ~quest fl.base else (fun () -> ()) in
  let quest_event = mk_event ~edge:"create" ~from:"" ~to_:"proposed" ~cycle:1
    ~commit:base_sha ~verdict:None ~reason:"" ~id
    ~extra:[("goal_type", json_str qtype);
            ("spec_file", json_str file_path);
            ("spec_sha256", json_str (Blueprint.sha256 raw));
            ("depends_on", `List (List.map json_str qdeps))] () in
  let node_seeds = List.map (fun (n : Quest_spec.node_spec) ->
    let explore_extra =
      if n.kind = Explore then
        (match n.target with Some t -> [("target", json_str t)] | None -> []) @
        (match n.max_iterations with Some m -> [("max_iterations", `Int m)] | None -> [])
      else [] in
    let nev = mk_event ~edge:"create" ~from:"" ~to_:"todo" ~cycle:1
      ~commit:None ~verdict:None ~reason:"" ~id
      ~extra:([("node_type", json_str "default");
               ("node_kind", json_str (node_kind_to_string n.kind));
               ("depends_on", `List (List.map json_str n.depends_on))] @ explore_extra) () in
    {
      Store_db.ns_node = canon_node_id n.id;
      ns_kind = node_kind_to_string n.kind;
      ns_lane = n.lane;
      ns_depends_on = n.depends_on;
      ns_event = nev;
    }) ordered in
  let prepared = match terminal with
    | None ->
        ignore (create_quest_with_nodes ~slug:quest ?commit:base_sha ~goal_type:qtype ~depends_on:qdeps
          ~quest_event ~nodes:node_seeds ());
        None
    | Some start ->
        let seed = seed_terminal ~quest ~qtype ~qdeps ~quest_event ~node_seeds in
        unwrap_cli_result (Quest_map_io.prepare_terminal ~root:(current_root ()) ~quest
          ~base:fl.base ~request:(`Create (raw,false)) ~seed ~desk:fl.prepare_desk start) in
  let node_summaries = List.map (fun (n : Quest_spec.node_spec) ->
    let st = { (fresh_state ()) with
               node_kind = n.kind;
               explore_target = n.target;
               explore_max_iterations = n.max_iterations } in
    let base = [
      ("node", json_str n.id);
      ("kind", json_str (node_kind_to_string n.kind));
      ("state", json_str "todo");
      ("deps", `List (List.map json_str n.depends_on));
      ("legal_edges", `List (List.map json_str (legal_edges_for n.kind "todo")));
    ] in
    let extra = if n.kind = Explore then [("explore", explore_json st)] else [] in
    `Assoc (base @ extra)) ordered in
  let lc_fields = match resolved_lc with
    | Some (lc, src) ->
        [ ("lifecycle", json_str (Backpack.lifecycle_to_string lc));
          ("lifecycle_source", json_str (Quest_spec.lifecycle_source_to_string src)) ]
    | None -> [] in
  let desk_fields =
    if not fl.prepare_desk then (if terminal=None then [] else ["dispatch",`Bool false])
    else
      let desk_path,grant = match prepared with
        | Some (row,dispatch) -> row.r_path,["dispatch",`Bool dispatch]
        | None ->
            let prep = unwrap_cli_result (Worktree.do_prepare_quest ?base:fl.base quest) in
            record_start ();
            Util.get_str prep "path" "",[] in
      let ready_ids =
        ordered
        |> List.filter_map (fun (n : Quest_spec.node_spec) ->
             if n.depends_on = [] then Some (json_str n.id) else None) in
      grant @ [ ("desk", json_str desk_path); ("ready", `List ready_ids) ] in
  with_warnings id true ([
    ("ok", `Bool true); ("quest", json_str quest); ("state", json_str "proposed");
    ("spec", json_str file_path); ("nodes", `List node_summaries);
  ] @ lc_fields @ desk_fields)

let delete_locked quest fl id =
  reject_fast fl;
  reject_approve_flags fl;
  reject_skip_verify_flags fl;
  check_slug quest;
  let reason = require_reason fl in
  let (qrow, qs, _, _, _) =
    match fold_quest quest with Some v -> v | None -> not_found "quest" quest in
  if qs.st = "deleted" || qrow.Store_db.q_status = "canceled" then illegal "deleted" "delete";
  if qrow.Store_db.q_status = "landed" then illegal "landed" "delete";
  let nodes = list_nodes quest in
  let any_blocked = List.exists (fun e ->
    match fold_node quest e with Some (_, s, _) -> s.st = "blocked" | None -> false) nodes in
  if any_blocked && not id.decider_human then
    err Names.e_human_required (`Assoc [("quest", json_str quest)])
      "An node is blocked; a human decision is required (BP3_DECIDER=human)." 1;
  let event = mk_event ~edge:"delete" ~from:qs.st ~to_:"deleted" ~cycle:1
    ~commit:None ~verdict:None ~reason ~id () in
  let open Syntax.Result_syntax in
  let* () = Map_store.check_member_cancellation ~root:(current_root ()) ~quest in
  ignore (cancel_quest ~slug:quest ~event);
  Ok (with_warnings id true [("ok", `Bool true); ("quest", json_str quest); ("state", json_str "deleted")])

(* Serialize the lifecycle read and cancellation with claim, CAS and
   settlement. The durable check also covers a crashed lock holder. *)
let do_quest_delete quest fl id =
  let root = current_root () in
  if Git_discover.discover root = None then
    unwrap_cli_result (delete_locked quest fl id)
  else
    unwrap_cli_result (Map_store.with_promotion_lock ~root (fun () ->
      delete_locked quest fl id))

(* Node deps (mvp.3): declared at node create, editable
   through the dep verb, always read back from ledger
   records. A dep cycle refuses at write time naming
   the cycle; deps stay mutable-but-logged. *)
let dep_quest quest =
  List.map (fun e ->
    match fold_node quest e with
    | Some (_, _, text) -> (e, deps_of_text text)
    | None -> (e, [])) (list_nodes quest)

let validate_deps quest self deps =
  List.iter check_slug deps;
  List.iter (fun d ->
    if fold_node quest d = None then not_found "node" d) deps;
  let dgraph = (self, deps) :: List.filter (fun (e, _) -> e <> self) (dep_quest quest) in
  match dep_cycle_through dgraph self with
  | Some cyc ->
      err Names.e_dep_cycle (`Assoc [("quest", json_str quest); ("node", json_str self);
        ("cycle", `List (List.map json_str cyc))])
        "Dep cycle refused at write time; break the named cycle." 1
  | None -> ()

let do_node_create quest node fl id =
  reject_fast fl;
  reject_approve_flags fl;
  reject_skip_verify_flags fl;
  check_slug quest; check_creatable node;
  let qt = match fold_quest quest with
    | Some (_, _, qt, _, _) -> qt
    | None -> not_found "quest" quest in
  let etype = (match fl.typ with Some t -> t | None -> "default") in
  (* validate node plan exists for non-default *)
  ignore (effective_knobs ~quest_type:qt ~node_type:etype);
  let nkind = match fl.kind with
    | None -> if qt = "direct" || etype = "direct" then Direct else Code
    | Some k ->
        (match node_kind_of_string k with
         | Some nk -> nk
         | None -> usage ("invalid --kind: " ^ k ^ " (expected code, direct, research, explore, human-gate, or human-actor)")) in
  let explore_target =
    if nkind = Explore then
      (match fl.target with
       | Some t when String.trim t <> "" -> Some (String.trim t)
       | _ -> usage "--target is required for --kind explore")
    else fl.target in
  let explore_max = if nkind = Explore then fl.max_iterations else None in
  if fold_node quest node <> None then
    err Names.e_exists (`Assoc [("quest", json_str quest); ("node", json_str node)]) "Node already exists." 1;
  let deps = List.map canon_node_id (parse_dep_list fl.depends_on) |> Quest_spec.dedup in
  validate_deps quest node deps;
  let st = { (fresh_state ()) with
             node_kind = nkind;
             explore_target;
             explore_max_iterations = explore_max } in
  let explore_extra =
    if nkind = Explore then
      (match explore_target with Some t -> [("target", json_str t)] | None -> []) @
      (match explore_max with Some m -> [("max_iterations", `Int m)] | None -> [])
    else [] in
  let root = current_root () and node = canon_node_id node in
  !Gitx.write_guard ();
  let row = unwrap_cli_result (Map_store.with_repo_write_r ~root (fun db repo_id ->
    let open Syntax.Result_syntax in
    let* link,record = Quest_map_io.reserve_correction db ~repo_id ~root ~quest ~node ~deps
        ~code:(nkind=Code && etype="default") in
    let event = mk_event ~edge:"create" ~from:"" ~to_:"todo" ~cycle:1
      ~commit:None ~verdict:None ~reason:"" ~id
      ~extra:(["node_type",json_str etype;"node_kind",json_str (node_kind_to_string nkind);
               "depends_on",`List (List.map json_str deps)] @ explore_extra @ link) () in
    let* row = Store_db.insert_node_row_in db ~repo_id ~quest ~node ~kind:(node_kind_to_string nkind)
        ~lane:"standard" ~depends_on:deps ~ts:event.ne_ts ~event in
    record (); Ok row)) in
  bump_statusline ~quest ~seq:row.n_seq;
  let extra_res = if nkind = Explore then [("explore", explore_json st)] else [] in
  with_warnings id true ([("ok", `Bool true); ("quest", json_str quest);
    ("node", json_str node); ("kind", json_str (node_kind_to_string nkind));
    ("state", json_str "todo"); ("cycle", `Int 1);
    ("deps", `List (List.map json_str deps));
    ("legal_edges", `List (List.map json_str (legal_edges_for nkind "todo")))] @ extra_res)

let do_node_dep quest node fl id =
  reject_fast fl;
  reject_approve_flags fl;
  reject_skip_verify_flags fl;
  check_slug quest; check_slug node;
  let reason = require_reason fl in
  let deps = match fl.depends_on with
    | Some _ -> parse_dep_list fl.depends_on
    | None -> usage "dep needs --depends-on <a,b> (empty clears)" in
  (match fold_quest quest with None -> not_found "quest" quest | Some _ -> ());
  (match fold_node quest node with
   | None -> not_found "node" node
   | Some (nrow, s, _) ->
       validate_deps quest node deps;
       let event = mk_event ~edge:"dep" ~from:s.st ~to_:s.st ~cycle:s.cycle
         ~commit:s.last_commit ~verdict:None ~reason ~id
         ~extra:[("depends_on", `List (List.map json_str deps))] () in
       ignore (update_node_deps ~quest ~node ~expect_seq:nrow.Store_db.n_seq
                 ~depends_on:deps ~event));
  (match fold_node quest node with
   | Some (_, s, text) ->
       with_warnings id true [("ok", `Bool true); ("quest", json_str quest);
         ("node", json_str node); ("state", json_str s.st); ("cycle", `Int s.cycle);
         ("deps", `List (List.map json_str (deps_of_text text)));
         ("legal_edges", `List (List.map json_str (legal_edges_for s.node_kind s.st)))]
   | None -> not_found "node" node)

let do_node_delete quest node fl id =
  reject_fast fl;
  reject_approve_flags fl;
  reject_skip_verify_flags fl;
  check_slug quest; check_slug node;
  let reason = require_reason fl in
  (match fold_quest quest with None -> not_found "quest" quest | Some _ -> ());
  (match fold_node quest node with
   | None -> not_found "node" node
   | Some (nrow, s, _) ->
       if s.st = "landed" || s.st = "deleted" then illegal_for s.node_kind s.st "delete";
       if s.st = "blocked" && not id.decider_human then
         err Names.e_human_required (`Assoc [("quest", json_str quest); ("node", json_str node)])
           "Deleting a blocked node requires a human (BP3_DECIDER=human)." 1;
       let event = mk_event ~edge:"delete" ~from:s.st ~to_:"deleted" ~cycle:s.cycle
         ~commit:s.last_commit ~verdict:None ~reason ~id () in
       ignore (append_node_event ~quest ~node ~expect_seq:nrow.Store_db.n_seq
                 ~next_state:"deleted" ~next_cycle:s.cycle ?next_last_commit:s.last_commit
                 ~event ()));
  with_warnings id true [("ok", `Bool true); ("quest", json_str quest);
    ("node", json_str node); ("state", json_str "deleted")]

let write_file_atomic ~path ~content =
  Util.mkdir_p (Filename.dirname path);
  let tmp = Printf.sprintf "%s.%d.tmp" path (Unix.getpid ()) in
  let oc = open_out_bin tmp in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> output_string oc content);
  Sys.rename tmp path

(* The grader's cold brief (induct-inline-as-default brief.1): a read.
   It exists only while the bound commit waits on its grade; the one
   caller input is a desk path, checked so it can carry nothing else.
   With --out <path>, writes the rendered brief atomically to disk and
   returns brief_path, brief_digest, and the 3-line pure prompt_stub. *)
let do_brief quest node tail =
  check_slug quest; check_slug node;
  let rec parse_args desk role out_path = function
    | [] -> (desk, Option.value role ~default:Backpack.Correctness, out_path)
    | f :: d :: rest when f = Names.flag_desk ->
        if desk <> None then usage ("duplicate " ^ Names.flag_desk);
        if not (Brief.desk_shape d) || not (Sys.file_exists d && Sys.is_directory d)
        then usage (Names.flag_desk ^ " needs an absolute path to an existing directory, printable ASCII with no space")
        else parse_args (Some d) role out_path rest
    | f :: r :: rest when f = Names.flag_role ->
        if role <> None then usage ("duplicate " ^ Names.flag_role);
        (match Backpack.grade_role_of_string r with
         | Some gr -> parse_args desk (Some gr) out_path rest
         | None ->
             usage (Names.flag_role ^ " must be " ^ String.concat "|" Backpack.valid_grade_roles))
    | f :: p :: rest when f = Names.flag_out ->
        if out_path <> None then usage ("duplicate " ^ Names.flag_out);
        if not (Brief.desk_shape p) then
          usage (Names.flag_out ^ " needs an absolute file path, printable ASCII with no space")
        else parse_args desk role (Some p) rest
    | _ ->
        usage (Names.verb_brief ^ " takes only " ^ Names.flag_desk ^ " <path>, "
               ^ Names.flag_role ^ " <" ^ String.concat "|" Backpack.valid_grade_roles
               ^ ">, and " ^ Names.flag_out ^ " <path>") in
  let (desk, role, out_path) = parse_args None None None tail in
  (match fold_quest quest with None -> not_found "quest" quest | Some _ -> ());
  let (_, s, _) = (match fold_node quest node with Some v -> v | None -> not_found "node" node) in
  let commit = (match s.st, s.bound with
    | "handed_off", Some c -> c
    | _ ->
        err Names.e_not_handed_off
          (`Assoc [("state", json_str s.st); ("legal_edges", `List (List.map json_str (legal_edges_for s.node_kind s.st)))])
          "A brief exists only for a commit waiting on its grade; re-read the node." 1) in
  let i = Brief.inputs ~quest ~node ~cycle:s.cycle ~commit ~upto:None in
  let rendered = Brief.render ~role ?desk i in
  let out_fields =
    match out_path with
    | None -> []
    | Some p ->
        write_file_atomic ~path:p ~content:rendered;
        let (digest, stub) = Brief.prompt_stub_of_rendered ~role ?desk ~brief_path:p ~rendered i in
        [ ("brief_path", json_str p);
          ("brief_digest", json_str digest);
          ("prompt_stub", json_str stub) ] in
  `Assoc ([ ("ok", `Bool true); ("quest", json_str quest); ("node", json_str node);
            ("cycle", `Int s.cycle); ("commit", json_str commit);
            ("role", json_str (Backpack.grade_role_to_string role));
            ("brief", json_str rendered) ] @ out_fields)

module Review = struct
  open Syntax.Result_syntax
  open Grade_evidence.Basis

  let events quest node =
    with_repo_read ~default:[] (fun db repo_id ->
      Store_db.read_node_events_in db ~repo_id ~quest ~node:(canon_node_id node))

  let latest edge events =
    List.rev events |> List.find_map (fun (ev:Store_db.ledger_event) ->
      if fold_edge ev.ev_edge = edge then Some (Store_db.event_to_json ev) else None)

  let read revision path =
    let open Code_lookup_io in
    let env = Unix.environment () and run = run_git and root = current_root () in
    match read_blob ~env ~run ~root ~commit:revision ~quest:path path with
    | Ok blob -> Ok (Some blob)
    | Error e when e.ce_code = Names.e_not_found -> Ok None
    | Error _ -> Error ["unreadable: " ^ path]

  let executable () = Unix.realpath Sys.executable_name

  let approved_revision ~quest history =
    List.rev history |> List.find_map (fun ev ->
          get_opt (Store_db.event_to_json ev) "review_revision")
        |> function Some revision -> Some revision
           | None -> read_quest_create_commit ~root:(current_root ()) ~quest

  let mechanical_from cycle history =
    match List.rev history |> List.find_opt (fun (ev:Store_db.ledger_event) ->
      List.mem ev.ev_edge ["grade";"resume";"block"]) with
    | Some ev when ev.ev_edge = "grade" && ev.ev_to_st = "todo" &&
                   ev.ev_verdict = Some "needs_fix" && ev.ev_cycle = cycle ->
        let j = Store_db.event_to_json ev in
        if get_opt j "fix_class" = Some "mechanical" && Util.member "evidence" j <> `Null
        then Some (cycle-1) else None
    | _ -> None

  (* An ad hoc skip cannot replace an existing Book obligation. Bind the
     approved Book when present; empty node lists carry no declarations. *)
  let ad_hoc_declaration revision quest =
    let* book = read revision (quest_json_path quest) in
    match bytes book with
    | None -> Ok None
    | Some raw ->
        let* j = Json_decode.run_string Json_decode.value raw in
        if get_opt j "quest" = Some quest && Util.member "nodes" (Util.member "chapters" j) = `List []
        then Ok None else Ok (Some (Blueprint.sha256 raw))

  let creation_event quest =
    with_repo_read ~default:None (fun db repo_id ->
      latest "create" (Store_db.read_quest_events_in db ~repo_id ~quest))
    |> require "creation"

  let resolve_review (row:Store_db.node_row) (s:Store.node_state) ~commit history =
    let quest = row.n_quest and node = row.n_node in
    let* revision = require "missing creation commit" (approved_revision ~quest history) in
    let* creation = creation_event quest in
    (* Ad hoc direct tasks may attest to earlier work. They still take
       landing policy from creation, never from that historical commit. *)
    let ad_hoc_skip = s.node_kind <> Code && get_opt creation "spec_file" = None in
    let* declaration_digest =
      if ad_hoc_skip then ad_hoc_declaration revision quest
      else if List.exists (fun ev -> get_opt (Store_db.event_to_json ev) "review_revision" <> None) history then
        let* book = read revision (quest_json_path quest) in
        (match get_opt creation "spec_file", bytes book with
         | Some _, None -> park "resume dropped declaration"
         | _, raw -> Ok (Option.map Blueprint.sha256 raw))
      else match get_opt creation "spec_file", get_opt creation "spec_sha256" with
        | Some _, None -> park "missing declaration"
        | _, digest -> Ok digest in
    let historical_direct = ad_hoc_skip && s.node_kind = Direct && declaration_digest = None in
    let* () = if is_ancestor revision commit || (historical_direct && is_ancestor commit revision)
      then Ok () else park "unrelated basis" in
    (* Avoid hashing the executable on inspection-only hosts. Reuse the
       exact approved blobs in the resolver, never re-read the working copy. *)
    let quest_type = Util.get_str creation "goal_type" "default" in
    let path = plan_path ~quest_type ~node_type:s.node_type in
    let* plan = read revision path in
    let* raw = require path (bytes plan) in
    let* knobs = approved_knobs raw in
    if ad_hoc_skip && declaration_digest = None then Ok (Skip knobs) else
    let* manifest = if not knobs.grade_required || s.node_kind <> Code then Ok None else
      let* manifest = read revision Layout.manifest_file in
      let* raw = require Layout.manifest_file (bytes manifest) in
      let* cfg = Backpack.parse raw |> Result.map_error (fun e -> [e]) in
      let+ _ = require "gate" cfg.execution_gate in manifest in
    let read rev p =
      if rev = revision && p = path then Ok plan
      else if rev = revision && p = Layout.manifest_file then Ok manifest
      else read rev p in
    let* artifact = read_file_r (executable ()) |> Result.map_error (fun _ -> ["missing binary"]) in
    let link = Option.bind (latest "create" history) (fun j -> get_opt j "correction_of") in
    let request = {repo=current_main_root ();quest;node;commit;cycle=s.cycle;revision;
      quest_type; node_type=s.node_type; kind=s.node_kind; lane=row.n_lane; declaration_digest;
      mechanical_from=mechanical_from s.cycle history; executable_digest=Blueprint.sha256 artifact} in
    match link with
    | None -> resolve ~read request
    | Some original ->
        (* Inherit every check and the full roster, even after a mechanical
           delta. Keep the new identity in the desk, binding and digest. *)
        let* created = require "correction" (latest "create" history) in
        if get_opt created "review_revision"<>Some revision || row.n_depends_on<>[original]
        then park "changed correction basis" else
        let* policy = resolve ~read {request with node=original;mechanical_from=None} in
        match policy with
        | Review (knobs,r) when r.differences=[] ->
            let contract_digest = Blueprint.sha256 (r.contract_digest^":"^node) in
            Ok (Review (knobs,{r with request={request with mechanical_from=None};contract_digest}))
        | _ -> park "changed correction contract"

  (* Human approvals do not need a grade. They must not replace a Book
     node, even via an ad hoc creation with the same identifier. *)
  let authorize_approval (row:Store_db.node_row) s head =
    let quest = row.n_quest in
    let history = events quest row.n_node in
    let* creation = creation_event quest in
    let* declared = match get_opt creation "spec_file", approved_revision ~quest history with
      | Some _, _ -> Ok true
      | None, None -> Ok false
      | None, Some revision ->
          let* book = read revision (quest_json_path quest) in
          match bytes book with
          | None -> Ok false
          | Some raw ->
              let+ spec = Quest_spec.parse_string raw in
              Option.is_some (Quest_spec.find_node spec row.n_node) in
    if not declared then Ok () else
    let* commit = require "approval target" head in
    let* policy = resolve_review row s ~commit history in
    match policy with Skip _ -> Ok () | Review _ -> park "graded declaration"

  let checks (r:review) =
    List.map (fun (o:Workload.obligation) ->
      let q,c,k = o.key in
      `Assoc ["quest",json_str q; "component",json_str c; "check",json_str k;
              "definition_digest",json_str o.definition_digest]) r.required

  let strings xs = `List (List.map json_str xs)
  let gate_command (r:review) =
    if r.gate <> "make check-full" then Ok r.gate else
    let+ receipt = read r.request.revision "scripts/receipt" in
    match receipt with Some _ -> "./scripts/receipt" | None -> r.gate

  let basis (r:review) gate_command =
    let q = r.request in
    `Assoc ["gate_command",json_str gate_command; "repo",json_str q.repo; "revision",json_str q.revision;
      "executable_sha256",json_str q.executable_digest; "executable",json_str (executable ());
      "contract_digest",json_str r.contract_digest; "gate",json_str r.gate;
      "is_tail",`Bool r.is_tail;
      "lane",json_str r.review_lane; "differences",strings r.differences;
      "roles",`Assoc (List.map (fun (role,tier) ->
        Backpack.grade_role_to_string role,json_str (Backpack.model_tier_to_string tier)) r.roles);
      "acceptance",strings r.acceptance; "required",`List (checks r);
      "baseline",(if r.required = [] then `Null else json_str q.revision)]

  let untrusted details =
    cli_error Names.e_human_required
      (`Assoc ["reason",json_str "untrusted_policy"; "details",strings details])
      "Block for human review; resume with an independently approved basis." 1

  let trust = function Ok x -> Ok x | Error errors -> untrusted errors

  let approved row s history =
    let* commit = match s.bound with Some c -> Ok c | None -> untrusted ["no handoff"] in
    let* policy = resolve_review row s ~commit history
      |> trust in
    match policy, latest "handoff" history with
    | Review (knobs,r), Some h ->
        let* command = gate_command r |> trust in
        if Util.member "review_basis" h = basis r command then
          let original = Option.bind (latest "create" history) (fun j -> get_opt j "correction_of") in
          Ok (knobs,r,command,original)
        else untrusted ["changed basis"]
    | _ -> untrusted ["missing or changed basis"]

  let status history =
    let state = review_state history in
    let tag, binding = match state.preparation with
      | Idle -> "idle",`Null | Reserved _ -> "reserved",`Null | Prepared (_,b) -> "prepared",b in
    let policy = match latest "handoff" history with
      | Some j -> Util.member "review_basis" j | None -> `Null in
    `Assoc ["status",json_str tag; "next_attempt",`Int state.next_attempt;
            "binding",binding; "basis",policy]

  let node_verdict ~include_changes ~events quest node =
    if events = [] then not_found "node" node;
    let qt = match fold_quest quest with Some (_, _, qt, _, _) -> Some qt | None -> None in
    let text = Store_db.events_to_ledger_text events in
    let s,_,deps = fold_ledger text in
    let tldr = node_tldr_opt ~quest ~node in
    match Render.node_verdict ~include_changes ?tldr ?quest_type:qt ~history:(history_of_text text)
            quest node s deps (timing_of_text text) with
    | `Assoc fs ->
        let _,rows = List.fold_left (fun (cycle,rows) (ev:Store_db.ledger_event) ->
          if fold_edge ev.ev_edge <> "grade" then ev.ev_cycle,rows else
          let data = Util.member "evidence" (Store_db.event_to_json ev) in
          let status = if data = `Null then "absent" else "verified" in
          ev.ev_cycle,(`Assoc ["cycle",`Int cycle;"status",json_str status;"proof",data]::rows))
          (1,[]) events in
        let evidence = List.rev rows in
        `Assoc (("preparation",status events)::("evidence",`List evidence)::fs)
    | other -> other

  let regular path =
    try (Unix.lstat path).st_kind = Unix.S_REG
    with Unix.Unix_error _ -> false

  let artifact binding name =
    let dir = Util.get_str binding "directory" "" in
    let path = Filename.concat dir name in
    try
      if Filename.basename name = name && Unix.realpath dir = dir && regular path then
        read_file_r path |> Result.map_error (fun _ -> ["missing " ^ name])
      else Error ["invalid " ^ name]
    with Unix.Unix_error _ | End_of_file -> Error ["missing " ^ name]

  let dispatch binding =
    let open Grade_evidence in
    let decoder =
      let open Json_decode in
      let item = strict_object ~scope:"launch" ~allowed:["role";"model";"brief_digest";"child_id"]
        (let+ specialist = role and+ model = exact "model" and+ digest = exact "brief_digest"
         and+ child = exact "child_id" in {specialist;model;digest;child}) in
      strict_object ~scope:"dispatch" ~allowed:["binding";"launches"]
        (let+ id = exact "binding" and+ launches = field "launches"
          (list_items ~field:"launches" (fun _ -> item)) in id,launches) in
    let* raw = artifact binding "dispatch.json" in
    let* id, launches = Json_decode.run_string decoder raw in
    let roles = match Util.member "roles" binding with `List xs -> xs | _ -> [] in
    let matches d = List.exists (fun role ->
      get_opt role "role" = Some (Backpack.grade_role_to_string d.specialist) &&
      get_opt role "model" = Some d.model && get_opt role "brief_digest" = Some d.digest) roles in
    let children = List.filter_map (fun d -> if d.child = "not-launched" then None else Some d.child) launches in
    if Some id <> get_opt binding "id" || List.length launches <> List.length roles ||
       duplicate (List.map (fun d -> d.specialist) launches) || duplicate children ||
       not (List.for_all matches launches) then Error ["inconsistent dispatch"]
    else Ok (launches,children,raw)

  let previous state =
    let collect acc binding =
      let* ids = acc in
      if Util.get_int binding "cycle" 0 <> state.review_cycle then Ok ids
      else if Util.member "previous" binding <> strings ids then untrusted ["changed dispatch history"]
      else
        let* _,children,_ = dispatch binding |> trust in
        if Grade_evidence.duplicate (ids @ children) then untrusted ["reused child"]
        else Ok (ids @ children) in
    List.fold_left collect (Ok []) (List.rev state.bindings)

  let append row id attempt step =
    let* row = with_repo_write_r (fun db repo_id ->
      if repo_id <> row.Store_db.n_repo_id then untrusted ["wrong repo"]
      else append_attempt_in db ~row ~id ~attempt step) in
    bump_statusline ~quest:row.n_quest ~seq:row.n_seq;
    Ok row

  let render (r:review) ~desk ~attempt ~gate_command ~original =
    let q = r.request in
    let inputs = Brief.inputs ~quest:q.quest ~node:q.node ~cycle:q.cycle ~commit:q.commit ~upto:None in
    let* book = read q.revision (quest_json_path q.quest) in
    let* context = read q.revision Layout.repo_context_file in
    let inputs = {inputs with quest_json=bytes book; context_json=bytes context; gate=Some r.gate} in
    let prepared = {Brief.basis_commit=q.revision; trusted_bp3=executable ();
      mandatory=r.acceptance @ List.map Yojson.Safe.to_string (checks r); gate_command} in
    let scope = match original with
      | None -> inputs
      | Some node -> {inputs with node} in
    let role (role,tier) =
      let name = Backpack.grade_role_to_string role in
      let brief_path = Layout.brief_file_path (Worktree.repo_evidence_dir ()) q.quest q.node q.cycle attempt name in
      let rendered = Brief.render_body ~prepared ~role ~desk
          ~join_line:(Brief.join_line_for ~role inputs) scope in
      let digest,stub = Brief.prompt_stub_of_rendered ~role ~desk ~brief_path ~rendered inputs in
      let fields = ["role",json_str name; "model",json_str (Backpack.model_tier_to_string tier);
        "brief_path",json_str brief_path; "brief_digest",json_str digest;
        "sha256",json_str (Blueprint.sha256 rendered)] in
      brief_path,rendered,fields,stub in
    Ok (List.map role r.roles)

  let safe_path path =
    Filename.is_relative path && not (String.contains path '\000') &&
    List.for_all (fun part -> not (List.mem part ["";".";".."])) (String.split_on_char '/' path)

  let makefiles = ["GNUmakefile";"makefile";"Makefile"]

  let rec selected_makefile revision = function
    | [] -> park "missing Make producer"
    | path::rest ->
        let* blob = read revision path in
        match blob with Some _ -> Ok path | None -> selected_makefile revision rest

  let producer_paths (r:review) command =
    let local path executable =
      let path = Option.value (Util.strip_prefix ~prefix:"./" path) ~default:path in
      if safe_path path && not (String.starts_with ~prefix:"-" path) then Ok [path,executable]
      else park "unsupported local gate" in
    match String.split_on_char ' ' r.gate |> List.filter ((<>) "") with
    | ["make";target] when valid_slug target ->
        let* approved = selected_makefile r.request.revision makefiles in
        let* candidate = selected_makefile r.request.commit makefiles in
        if approved <> candidate then park "Make producer changed"
        else Ok ((approved,false)::(if command = "./scripts/receipt" then
          ["scripts/receipt",true;"scripts/red-first",true] else []))
    | ["true"] -> Ok [] (* explicit external command, no repository producer *)
    | [("sh"|"bash"|"python3"|"node");path] -> local path false
    | [path] when String.starts_with ~prefix:"./" path -> local path true
    | _ -> park "unresolved gate producer"

  (* Only self-contained Make producers are resolvable. Do not execute
     Make to discover dependencies while inspecting an unreviewed tree. *)
  let indirect_make bytes =
    let target = Str.regexp "^[a-zA-Z0-9_.-]+:[ a-zA-Z0-9_.-]*$" in
    let assignment = Str.regexp "^\\(export[ ]+\\)?[A-Z_]+ *[:?]?=" in
    let direct line =
      let words = Str.split (Str.regexp "[^a-zA-Z0-9_]+") line in
      not (List.exists (fun word ->
        List.mem (String.lowercase_ascii word) ["make";"make_command";"gmake";"bmake";"eval"]) words) in
    (* A leading tab need not start a recipe before the first target. *)
    let directive = Str.regexp "^\\([-s]?include\\|-?load\\)\\([ \t]\\|$\\)" in
    let supported raw =
      let line = String.trim raw in
      String.for_all (fun c -> c = '\t' || c >= ' ') raw &&
      not (Str.string_match directive line 0) &&
      not (String.ends_with ~suffix:"\\" line) &&
      (line = "" || String.starts_with ~prefix:"#" line ||
       Str.string_match target line 0 ||
       (direct line && (String.starts_with ~prefix:"\t" raw ||
                        Str.string_match assignment line 0))) in
    let lines = Str.global_replace (Str.regexp_string "\r\n") "\n" bytes in
    not (List.for_all supported (String.split_on_char '\n' lines))

  let producers (r:review) command =
    let* required = producer_paths r command in
    let request = r.request in
    let* candidate = read request.commit Layout.manifest_file in
    let* manifest = require Layout.manifest_file (bytes candidate) in
    let* cfg = Backpack.parse manifest |> Result.map_error (fun m -> [m]) in
    if cfg.execution_gate <> Some r.full_gate
       || Grade_evidence.Basis.resolve_tier_gate cfg ~is_tail:r.is_tail <> Some r.gate
    then park "gate changed" else
    let one (path,executable) =
      let* () = if safe_path path then Ok () else park path in
      let* original = read request.revision path in
      let* candidate = read request.commit path in
      let* original = require path original in
      let* candidate = require path candidate in
      if (List.mem path makefiles && indirect_make original.bytes) ||
         original.mode <> candidate.mode || original.bytes <> candidate.bytes ||
         (executable && candidate.mode <> "100755") then park path
      else Ok (path,original) in
    Grade_evidence.Observations.traverse one required

  let verify_producers desk files =
    let check (path,(blob:Blueprint.blob)) =
      let selected = if not (List.mem path makefiles) then Some path else
        let entries = Array.to_list (Sys.readdir desk) in
        List.find_opt (fun file -> List.mem file entries) makefiles in
      let file = Filename.concat desk path in
      if selected <> Some path || Unix.realpath file <> Filename.concat (Unix.realpath desk) path ||
         (Unix.lstat file).st_kind <> Unix.S_REG then untrusted [path] else
      let* bytes = read_file_r file in
      if bytes = blob.bytes then Ok () else untrusted [path] in
    result_iter check files

  let receipt_facts commit =
    let git args =
      let out,rc = git_out args in
      if rc = 0 then Ok out else Error ["receipt git read"] in
    let* subject = git ["show";"-s";"--format=%s";commit] in
    let header = "receipt " ^ Brief.short commit ^ " " ^ subject in
    let open Grade_evidence.Observations in
    let* roots = git ["rev-list";"--parents";"-n";"1";commit] in
    if roots = commit then Ok {header;delta="tests: initial commit";na=Some "root commit";green=None}
    else
      let diff flags paths = git (["diff"] @ flags @ [commit^"^";commit;"--"] @ paths) in
      let* stats = diff ["--numstat"] ["test/";"extensions/bp3/test/"] in
      let lines raw = String.split_on_char '\n' raw |> List.filter ((<>) "") in
      let count s = Option.value (int_of_string_opt s) ~default:0 in
      let files,added,deleted = List.fold_left (fun ((n,a,d) as acc) line ->
        match String.split_on_char '\t' line with
        | plus::minus::_ -> n+1,a+count plus,d+count minus
        | _ -> acc) (0,0,0) (lines stats) in
      let delta = Printf.sprintf "tests: %d file(s) changed (+%d/-%d lines under test/)" files added deleted in
      let* changed = diff ["--name-only";"--diff-filter=AM"] [] in
      let* all = diff ["--name-only"] [] in
      let test p = String.starts_with ~prefix:"test/" p ||
        List.exists (fun suffix -> String.ends_with ~suffix p) ["_test.ml";"_test.sh";".test.ts"] ||
        (String.starts_with ~prefix:"test_" (Filename.basename p) && Filename.check_suffix p ".ml") in
      let tests = List.filter test (lines changed) in
      let parent = commit ^ "^" in
      let* project = read parent "dune-project" in
      let* selector = read parent "scripts/check-changed.sh" in
      let* table = read (if List.mem "test/suites.tsv" tests then commit else parent) "test/suites.tsv" in
      let* selected = match selector,table with
        | Some {mode="100755";_},Some t when tests <> [] -> suite_selected ~table:t.bytes tests
        | _ -> Ok false in
      let runnable p = (project <> None && String.starts_with ~prefix:"test/unit/" p) ||
        (String.starts_with ~prefix:"test/" p && Filename.check_suffix p ".sh") in
      let na = if tests = [] then Some "no test files changed"
        else if selected || List.exists runnable tests then None else Some "no runnable test suite matched" in
      let kind k = String.starts_with ~prefix:(k^":") subject || String.starts_with ~prefix:(k^"(") subject in
      let green = if kind "refactor" then Some "refactor"
        else if kind "test" && List.for_all test (lines all) then Some "test-only" else None in
      Ok {header;delta;na;green}

  let invalid details =
    let reason = match details with
      | (("duplicate"|"missing"|"unexpected_role"|"replay") as name)::_ -> name
      | _ -> "invalid_proof" in
    let code = if List.exists (fun s -> s = "commit_mismatch" || String.ends_with ~suffix:": commit_mismatch" s) details then Names.e_commit_mismatch else Names.e_invalid_spec in
    cli_error code (`Assoc ["reason",json_str reason;"details",strings details])
      "Retain complete original proof for this prepared attempt." 1

  let checked = function Ok v -> Ok v | Error details -> invalid details

  let verify_briefs binding =
    let roles = match Util.member "roles" binding with `List xs -> xs | _ -> [] in
    let check role =
      let path = Util.get_str role "brief_path" "" in
      if not (regular path) then invalid ["missing";path] else
      let* rendered = read_file_r path in
      if get_opt role "sha256" = Some (Blueprint.sha256 rendered) &&
         get_opt role "brief_digest" = Some (Brief.digest_of rendered)
      then Ok () else invalid ["brief_digest";path] in
    result_iter check roles

  let read_index binding path =
    let dir = Util.get_str binding "directory" "" in
    let name = Filename.basename path in
    if path <> Filename.concat dir name || name <> "evidence.json" then invalid ["index path"]
    else
      let* raw = artifact binding name |> checked in
      let* idx = Json_decode.run_string Grade_evidence.Observations.index raw |> checked in
      if Some idx.commit <> get_opt binding "commit" then invalid ["commit_mismatch"]
      else if Some idx.binding <> get_opt binding "id" then invalid ["replay"]
      else Ok idx

  let verify_files (r:review) binding idx previous command =
    let open Grade_evidence in
    let open Observations in
    let* launches,_,dispatch_bytes = dispatch binding |> checked in
    let* () = if List.exists (fun d -> d.child = "not-launched") launches then invalid ["missing"] else Ok () in
    let* names = references ~required:r.required launches idx |> checked in
    let* raw = artifact binding "retained.json" |> checked in
    let* id,hashes = Json_decode.run_string (retained names) raw |> checked in
    let* () = if id <> idx.binding then invalid ["replay"] else Ok () in
    let read_file name = if name = "dispatch.json" then Ok dispatch_bytes else artifact binding name in
    let* files = collect ~read:read_file ~hashes |> checked in
    let* packet,runs = unpack ~files ~binding:id ~commit:idx.commit ~launches |> checked in
    let* receipt = if command = "./scripts/receipt" then
        let+ facts = receipt_facts idx.commit |> checked in Some facts
      else Ok None in
    let blob path = if safe_path path then
      match read idx.commit path with Ok b -> bytes b | Error _ -> None else None in
    let desk = Util.get_str binding "desk" "" in
    let* answers,gate_passed,checks = inspect ~desk ~blob ~previous ~launches
      ~binding:id ~packet ~runs ~review:r ~command ~receipt |> checked in
    let workload = List.assoc_opt "workload.json" files in
    let expected = Workload_evidence.{binding=id; revision=idx.commit;
      baseline=get_opt (Util.member "basis" binding) "baseline"} in
    let support = match workload with None -> Ok () | Some raw ->
      support ~binding:id ~required:r.required raw (List.assoc "measurements.json" files) in
    let errors = match support with Ok () -> [] | Error es -> es in
    let* decision = match aggregate ~support_errors:errors ~policy:r.policy ~roles:(List.map fst r.roles)
      ~acceptance:r.acceptance ~checks ~gate_passed ~required:r.required ~expected ~workload answers with
      | Error (Owner_class es) -> cli_error Names.e_human_required
          (`Assoc ["reason",json_str "owner_class"; "details",strings es])
          "Block for human review." 1
      | Error (Invalid_proof es) -> invalid es
      | Ok d -> Ok d in
    let results = List.map (fun d -> `Assoc ["child_id",json_str d.child;
      "brief_digest",json_str d.digest; "answer",Yojson.Safe.from_string (List.assoc (result_name d) files)]) launches in
    let evidence = `Assoc ["binding",binding; "results",`List results;
      "gate_passed",`Bool gate_passed; "checks",`List (List.map (fun (name,ok) ->
        `Assoc ["check",json_str name;"passed",`Bool ok]) checks);
      "workload",workload_json decision.workload_report;
      "retained",Yojson.Safe.from_string raw] in
    Ok (decision,evidence)

  let verify_observations ~row ~s ~history ~path binding =
    let* knobs,r,command,_ = approved row s history in
    let* index = read_index binding path in
    let state = review_state history in
    let* prior = match state.bindings with
      | current::rest when current = binding -> previous {state with bindings=rest}
      | _ -> invalid ["replay"] in
    let* () = if strings prior = Util.member "previous" binding then Ok () else invalid ["changed history"] in
    let* () = verify_briefs binding in
    let* files = producers r command |> trust in
    let* () = verify_producers (Util.get_str binding "desk" "") files in
    let+ decision,evidence = verify_files r binding index prior command in
    knobs,decision,evidence

  let index_path binding =
    Filename.concat (Util.get_str binding "directory" "") "evidence.json"

  let submitted history path =
    let state = review_state history in
    List.exists (fun b -> index_path b = path) state.bindings

  let checked_desk ~row binding =
    let run_id = Util.get_str binding "run_id" "" in
    let refuse () = cli_error Names.e_worktree
      (`Assoc ["run_id",json_str run_id;"reason",json_str "desk identity"])
      "Keep the disputed desk for inspection; do not cast." 1 in
    try match Worktree.grade_identity ~quest:row.Store_db.n_quest ~node:row.n_node ~run_id
            ~commit:(Util.get_str binding "commit" "") with
    | Ok (r,identity) when identity = Util.member "identity" binding &&
                            Some r.r_path = get_opt binding "desk" -> Ok r
    | _ -> refuse ()
    with Unix.Unix_error _ | Sys_error _ -> refuse ()

  let verify_cast ~row ~s ~history ~path fl =
    let* binding = match (review_state history).preparation with
      | Prepared (_,b) when path = index_path b -> Ok b
      | _ when submitted history path -> invalid ["replay"]
      | Prepared _ -> invalid ["invalid_proof";"index path"]
      | _ ->
          let* _ = approved row s history in
          invalid ["missing";"prepared attempt"] in
    let* () = match fl.release_desk with
      | Some run when Some run <> get_opt binding "run_id" -> invalid ["invalid_proof";"release_desk"]
      | _ -> Ok () in
    let* _ = checked_desk ~row binding in
    let* knobs,d,evidence = verify_observations ~row ~s ~history ~path binding in
    let rules = if fl.rule_ids = [] then None else Some fl.rule_ids in
    let* () = match Grade_evidence.assert_flags d ~verdict:fl.verdict
        ~verify:fl.verify_verdict ~mechanical:fl.mechanical ~rules with
      | Ok _ -> Ok () | Error _ -> invalid ["aggregate mismatch"] in
    Ok (knobs,d,binding,evidence)

  let cast ~row ~s ~history ~path fl =
    try verify_cast ~row ~s ~history ~path fl with
    | Unix.Unix_error _ | Sys_error _ | End_of_file | Yojson.Json_error _ ->
        invalid ["unreadable evidence or desk"]

  let consume ~row ~next_state ~next_cycle ~event =
    let* saved = with_repo_write_r (fun db repo_id ->
      if repo_id <> row.Store_db.n_repo_id then untrusted ["wrong repo"] else
      Store_db.consume_grade_in db ~row ~next_state ~next_cycle ~event) in
    bump_statusline ~quest:saved.n_quest ~seq:saved.n_seq;
    Ok ()

  let publish row id attempt (r:review) previous gate_command producers ~original =
    let q = r.request in
    let run_id = grade_run_id ~node:q.node ~cycle:q.cycle ~attempt in
    let* record,identity = Worktree.fresh_grade ~quest:q.quest ~node:q.node ~run_id ~commit:q.commit in
    let desk = record.Worktree.r_path in
    let* () = verify_producers desk producers in

    let* rendered = render r ~desk ~attempt ~gate_command ~original
      |> trust in
    let root = Filename.dirname (Layout.brief_file_path (Worktree.repo_evidence_dir ())
      q.quest q.node q.cycle attempt "correctness") in
    Util.mkdir_p root;
    let directory = Filename.concat (Unix.realpath root) run_id in
    Unix.mkdir directory 0o700;
    List.iter (fun (path,content,_,_) ->
      let oc = open_out_gen [Open_wronly;Open_creat;Open_excl;Open_binary] 0o600 path in
      Fun.protect ~finally:(fun () -> close_out_noerr oc)
        (fun () -> output_string oc content; flush oc)) rendered;
    let fields = ["quest",json_str q.quest; "node",json_str q.node; "commit",json_str q.commit;
      "cycle",`Int q.cycle; "attempt",`Int attempt; "run_id",json_str run_id; "desk",json_str desk;
      "identity",identity; "directory",json_str directory; "previous",strings previous;
      "basis",basis r gate_command; "gate_command",json_str gate_command;
      "roles",`List (List.map (fun (_,_,fields,_) -> `Assoc fields) rendered)] in
    let digest = Blueprint.sha256 (Yojson.Safe.to_string (`Assoc fields)) in
    let binding = `Assoc (("id",json_str digest)::fields) in
    let* _ = append row id attempt (Prepare binding) in
    Ok (`Assoc ["run_id",json_str run_id; "desk",json_str desk; "lane",json_str r.review_lane;
      "binding",binding; "required",`List (checks r);
      "roles",`List (List.map (fun (_,_,fields,stub) ->
        `Assoc (("prompt_stub",json_str stub)::fields)) rendered)])

  let prepare ~quest ~node ~attempt ~id ~expect_seq =
    let* row,s = match fold_node quest node with
      | Some (row,s,_) when s.st = "handed_off" -> Ok (row,s)
      | Some (_,s,_) -> illegal_result s.node_kind s.st "prepare-grades"
      | None -> cli_not_found "node" node in
    let history = events quest node in
    let* () = match expect_seq with
      | Some seq when seq <> row.n_seq ->
          Store_db.stale_world_err ~quest ~node ~expected_seq:seq ~actual_seq:row.n_seq
      | _ -> Ok () in
    let* _,r,command,original = approved row s history in
    let* files = producers r command |> trust in
    let* previous = previous (review_state history) in
    let* reserved = append row id attempt Reserve in
    Worktree.with_desk_lock (fun () -> publish reserved id attempt r previous command files ~original)

  let run ~quest ~node ~attempt ~id ~expect_seq =
    let result =
      try prepare ~quest ~node ~attempt ~id ~expect_seq
      with
      | Sys_error message | Unix.Unix_error (_,_,message) ->
          cli_error Names.e_io (`Assoc ["detail",json_str message]) "Cannot publish grade." 1
      | Verdict (code,j) -> cli_error_of_db_error code j in
    match result with
    | Ok prep -> prep
    | Error ce ->
        let history = events quest node in
        let state = review_state history in
        let fields = match ce.ce_facts with `Assoc fs -> fs | _ -> [] in
        let committed = List.exists (fun (ev:Store_db.ledger_event) ->
          ev.ev_cycle = state.review_cycle && fold_edge ev.ev_edge = "handoff") history in
        err ce.ce_code (`Assoc (["handoff_committed",`Bool committed;
          "next_attempt",`Int state.next_attempt] @ fields))
          (ce.ce_guidance ^ " Re-read the node; never repeat a committed handoff.") ce.ce_exit
end

let node_verdict = Review.node_verdict

let cleanup_grade_briefs (r : Worktree.record) =
  let prefix = "grade-" ^ r.r_node ^ "-" in
  match Util.strip_prefix ~prefix r.r_run with
  | Some tag when String.length tag >= 4 && tag.[0] = 'c' && Tx.contains tag "-a" ->
      let brief_dir =
        Layout.join_path (Worktree.repo_evidence_dir ())
          (String.concat "/" [ Layout.briefs_desks_subdir; r.r_quest; r.r_node ]) in
      if Sys.file_exists brief_dir && Sys.is_directory brief_dir then begin
        let file_prefix = tag ^ "-" in
        (try
           Sys.readdir brief_dir
           |> Array.iter (fun name ->
                  if String.starts_with ~prefix:file_prefix name && Filename.check_suffix name ".md" then
                    (try Unix.unlink (Filename.concat brief_dir name)
                     with Unix.Unix_error _ -> ()))
         with Sys_error _ -> ());
        ignore (Worktree.prune_desk_empty_parents (Filename.concat brief_dir file_prefix))
      end
  | _ -> ()

let quest_rollup_tail quest =
  let (view, _, _, _) = quest_view ~include_changes:false quest in
  let fs = match view with `Assoc xs -> xs | _ -> [] in
  let ready = dlist fs "ready" in
  let fin = dstr fs "fin" = "goal_fin" in
  [ ("quest_ready", `List ready); ("quest_fin", `Bool fin) ]

let approval_target_context quest =
  let desk =
    match Worktree.load_record (Worktree.quest_run_id quest) with
    | Some r ->
        let p = Worktree.abs_path r.r_path in
        if Sys.file_exists p && Sys.is_directory p then Some p else None
    | None -> None in
  let git_root = Option.value ~default:(current_root ()) desk in
  let head_commit = Store.resolve_commit_in ~root:git_root "HEAD" in
  (desk, git_root, head_commit)

let node_tldr_in_root ~root ~quest ~node =
  let p = Filename.concat root (quest_json_path quest) in
  if Sys.file_exists p && not (Sys.is_directory p) then
    let raw = read_file_or p "" in
    tldr_of_spec (Result.to_option (Quest_spec.parse_string raw)) node
  else None

let ready_todo_human_nodes ?quest () =
  let quests =
    match quest with
    | Some q -> [ q ]
    | None -> list_quests () in
  quests
  |> List.concat_map (fun q ->
       match fold_quest q with
       | Some (qrow, qs, _qt, qdeps, _)
         when qrow.Store_db.q_status = "active"
              && qs.st <> "deleted"
              && List.for_all quest_dep_satisfied qdeps ->
           list_nodes q
           |> List.filter_map (fun n ->
                match fold_node q n with
                | Some (nrow, s, text)
                  when s.st = "todo"
                       && (s.node_kind = Human_actor || s.node_kind = Human_gate) ->
                    let node_deps = deps_of_text text in
                    let deps_ok =
                      List.for_all (fun d ->
                        match fold_node q d with
                        | Some (_, ds, _) -> ds.st = "landed" || ds.st = "deleted"
                        | None -> false) node_deps in
                    if deps_ok then
                      Some {
                        pa_quest = q;
                        pa_node = n;
                        pa_kind = node_kind_to_string s.node_kind;
                        pa_seq = nrow.Store_db.n_seq;
                      }
                    else None
                | _ -> None)
       | _ -> [])

let resolve_pending_approval ~quest ~node : (string * string, cli_err) result =
  let open Syntax.Result_syntax in
  match quest, node with
  | Some q, Some n ->
      let* () = check_slug_r q in
      let* () = check_slug_r n in
      Ok (q, n)
  | Some q, None ->
      let* () = check_slug_r q in
      let* () =
        match fold_quest q with
        | Some _ -> Ok ()
        | None -> cli_not_found "quest" q in
      let+ chosen = select_pending_approval ~quest:q (ready_todo_human_nodes ~quest:q ()) in
      (chosen.pa_quest, chosen.pa_node)
  | None, None ->
      let+ chosen = select_pending_approval (ready_todo_human_nodes ()) in
      (chosen.pa_quest, chosen.pa_node)
  | None, Some _ ->
      cli_usage "approve cannot take <node> without <quest>"

let do_approve_show quest node =
  check_slug quest; check_slug node;
  (match fold_quest quest with None -> not_found "quest" quest | Some _ -> ());
  let (nrow, s, _) =
    match fold_node quest node with Some v -> v | None -> not_found "node" node in
  if (s.node_kind <> Human_gate && s.node_kind <> Human_actor) || s.st <> "todo" then
    illegal_for s.node_kind s.st Names.edge_approve;
  let (desk, _, head_commit) = approval_target_context quest in
  let tldr =
    match desk with
    | Some d ->
        (match node_tldr_in_root ~root:d ~quest ~node with
         | Some _ as t -> t
         | None -> node_tldr_opt ~quest ~node)
    | None -> node_tldr_opt ~quest ~node in
  `Assoc [
    ("ok", `Bool true);
    ("quest", json_str quest);
    ("node", json_str node);
    ("kind", json_str (node_kind_to_string s.node_kind));
    ("tldr", opt_str tldr);
    ("desk", opt_str desk);
    ("seq", `Int nrow.Store_db.n_seq);
    ("head_commit", opt_str head_commit);
  ]

let release_grade ~row binding =
  let open Syntax.Result_syntax in
  let remove () =
    let* desk = Review.checked_desk ~row binding in
    let* result = Worktree.release_record desk false in
    cleanup_grade_briefs desk;
    Ok result in
  match remove () with
  | Ok j ->
      let pending = if Util.get_bool j "metadata_pending" false then
          ["metadata_pending",`Bool true;"release_warning",Util.member "warning" j]
        else [] in
      ("released",`Bool true)::pending
  | Error ce -> ["released",`Bool false;
      "release_error",`Assoc ["code",json_str ce.ce_code;"guidance",json_str ce.ce_guidance]]

let grade_result ~quest ~node ~row ~(s:node_state) ~node_text ~reason ~id fl =
  let open Syntax.Result_syntax in
  let history = Review.events quest node in
  let* () = match fl.evidence with
    | Some path when s.st <> "handed_off" && Review.submitted history path ->
        Review.invalid ["replay"]
    | _ when s.st <> "handed_off" -> illegal_result s.node_kind s.st "grade"
    | _ -> Ok () in
  let bound = Option.value s.bound ~default:"" in
  let* () = match fl.commit with
    | Some c when Option.value (resolve_commit c) ~default:c <> bound ->
        cli_error Names.e_commit_mismatch (`Assoc ["commit",json_str c;"bound",json_str bound])
          "Verdict must bind the exact current commit; re-read and retry." 1
    | _ -> Ok () in
  let* path = match fl.evidence with
    | Some path -> Ok path
    | None -> Review.invalid ["missing";"--evidence"] in
  let* knobs,d,binding,evidence = Review.cast ~row ~s ~history ~path fl in
  let eff_cap = effective_cycle_cap ~base_cap:knobs.max_cycles ~cap_resumes:s.cycle_cap_resumes in
  let next_state,next_cycle =
    if d.outcome = "ship" && d.verification <> "fail" then
      (if knobs.auto_land then "landed" else "approved"),s.cycle
    else if not d.all_mechanical && s.cycle >= eff_cap then "blocked",s.cycle
    else "todo",s.cycle+1 in
  let handoff_sv = Store.pending_handoff_skip_verify ~commit:bound node_text in
  let sv_extra = match handoff_sv with Some sv -> skip_verify_json_fields sv | None -> [] in
  let consumed = Util.member "id" binding in
  let cap_event_extra =
    if next_state = "blocked" then
      [ ("block_kind", json_str "cycle_cap"); ("cycle_cap", `Int eff_cap) ]
    else [] in
  let extra = ["consumed",consumed;"evidence",evidence;"verify_verdict",json_str d.verification] @
    (if d.all_mechanical then ["fix_class",json_str "mechanical"] else []) @
    (if d.rules <> [] then ["rule_ids",Review.strings d.rules] else []) @
    sv_extra @ cap_event_extra in
  let event = mk_event ~edge:"grade" ~from:s.st ~to_:next_state ~cycle:next_cycle
    ~commit:s.last_commit ~verdict:(Some d.outcome) ~reason ~id ~extra () in
  let ns_for_cap = { s with st = next_state; cycle = next_cycle; blocked_by_cycle_cap = (next_state = "blocked") } in
  let (_, _, next_esc) = cap_info_of_base ~base_cap:knobs.max_cycles ns_for_cap in
  let cap_out = [ ("cycle_cap", `Int eff_cap); ("next_escalation_cycle", opt_int next_esc) ] @ sv_extra in
  Worktree.with_desk_lock (fun () ->
    let* _ = Review.checked_desk ~row binding in
    let* () = Review.consume ~row ~next_state ~next_cycle ~event in
    let decision = ["verdict",json_str d.outcome;"mechanical",`Bool d.all_mechanical;
        "verify_verdict",json_str d.verification;"rule_ids",Review.strings d.rules;
        "consumed",consumed] in
    let tail = match fl.release_desk with
      | None -> []
      | Some _ -> release_grade ~row binding @ quest_rollup_tail quest in
    let status = match next_state with "landed" -> ["fin",json_str "node_fin"]
      | "blocked" -> ["human_action_required",`Bool true;"block_kind",json_str "cycle_cap"] | _ -> [] in
    Ok (with_warnings id true (["ok",`Bool true;"quest",json_str quest;"node",json_str node;
      "kind",json_str (node_kind_to_string s.node_kind);"state",json_str next_state;
      "cycle",`Int next_cycle;"commit",opt_str s.last_commit;
      "legal_edges",Review.strings (legal_edges_for s.node_kind next_state)] @ status @ cap_out @ decision @ tail)))

let do_update quest node edge fl id =
  reject_fast fl;
  if edge <> "approve" then reject_approve_flags fl
  else if fl.show then usage "--show is only valid on bp3 q approve";
  if edge <> "handoff" then reject_skip_verify_flags fl;
  check_slug quest; check_slug node;
  if not (List.mem edge ["handoff"; "grade"; "land"; "approve"; "iterate"; "block"; "resume"]) then
    usage ("unknown edge: " ^ edge);
  let reason =
    if edge = "iterate" then
      (match fl.note with
       | Some n when n <> "" -> n
       | _ -> (match fl.reason with Some r when r <> "" -> r | _ -> usage "--note or --reason is required for iterate"))
    else require_reason fl in
  let (_, _, qt, deps, _) = match fold_quest quest with Some v -> v | None -> not_found "quest" quest in
  let knobs = quest_knobs qt in
  let (nrow, s, node_text) = (match fold_node quest node with Some v -> v | None -> not_found "node" node) in
  let expect_seq = nrow.Store_db.n_seq in
  let append ns event =
    ignore (append_node_event ~quest ~node ~expect_seq ~next_state:ns.st ~next_cycle:ns.cycle
              ?next_last_commit:ns.last_commit ~event ()) in
  let finish ?(extra_warnings = []) ns event =
    append ns event;
    with_warnings ~extra:extra_warnings id true [("ok", `Bool true); ("quest", json_str quest);
      ("node", json_str node); ("kind", json_str (node_kind_to_string ns.node_kind));
      ("state", json_str ns.st); ("cycle", `Int ns.cycle);
      ("commit", (match ns.last_commit with Some c -> json_str c | None -> `Null));
      ("legal_edges", `List (List.map json_str (legal_edges_for ns.node_kind ns.st)))] in
  let land_and_advance ~from_state ~ns ~edge ~verdict ?(extra = []) ?(result_extra = []) () =
    let event = mk_event ~edge ~from:from_state ~to_:"landed" ~cycle:ns.cycle
      ~commit:ns.last_commit ~verdict ~reason ~id ~extra () in
    append {ns with st="landed"} event;
    with_warnings id true ([("ok", `Bool true); ("quest", json_str quest);
      ("node", json_str node); ("kind", json_str (node_kind_to_string ns.node_kind));
      ("state", json_str "landed"); ("fin", json_str "node_fin"); ("cycle", `Int ns.cycle);
      ("commit", (match ns.last_commit with Some c -> json_str c | None -> `Null));
      ("legal_edges", `List [])] @ result_extra) in
  match edge with
  | "handoff" ->
      if s.st <> "todo" || s.node_kind = Human_gate || s.node_kind = Human_actor then illegal_for s.node_kind s.st edge;
      let raw = (match fl.commit with Some c -> c | None -> usage "--commit is required for handoff") in
      let full = (match resolve_commit raw with Some f -> f
        | None -> err Names.e_commit_mismatch (`Assoc [("commit", json_str raw)])
            "Commit does not exist; bind an existing commit." 1) in
      if worktree_dirty () then
        err Names.e_dirty_tree (`Assoc []) "Worktree is dirty; clean it and retry." 1;
      let blocked_by = List.filter (fun d -> not (quest_dep_satisfied d)) deps in
      if blocked_by <> [] then
        err Names.e_dependency (`Assoc [("blocked_by", `List (List.map json_str blocked_by))])
          "Dependencies are not landed yet." 1;
      let node_deps = (match fold_node quest node with
        | Some (_, _, text) -> deps_of_text text | None -> []) in
      let node_blocked = List.filter (fun d ->
        match fold_node quest d with
        | Some (_, ds, _) -> ds.st <> "landed" && ds.st <> "deleted"
        | None -> true) node_deps in
      if node_blocked <> [] then
        err Names.e_dependency (`Assoc [("blocked_by", `List (List.map json_str node_blocked))])
          "Node deps are not landed yet." 1;
      let missing = missing_ancestors
        ~is_ancestor
        ~fold_dep:(fun d ->
          match fold_node quest d with
          | Some (_, ds, _) -> Some (ds.st, ds.last_commit)
          | None -> None)
        node_deps full in
      if missing <> [] then
        err Names.e_missing_ancestor
          (`Assoc [("commit", json_str full);
                   ("missing", `List (List.map (fun (d, c) ->
                     `Assoc [("node", json_str d); ("commit", json_str c)]) missing))])
          "Rebase or merge landed dependency commits before handoff." 1;
      (match Brief.pending_resume_baseline (Metrics.edges_of_text node_text) with
       | Some rb when not (is_ancestor rb full) ->
           err Names.e_missing_ancestor
             (`Assoc [("commit", json_str full);
                      ("resume_baseline", json_str rb);
                      ("missing", `List [ `Assoc [("node", json_str node); ("commit", json_str rb)] ])])
             "Commit does not descend from the human resume baseline; rebase or merge it before handoff." 1
       | _ -> ());
      let touched = commit_touched_paths full in
      (match s.node_kind with
       | Research | Explore ->
           let node_state_of other =
             match fold_node quest other with Some (_, ds, _) -> Some ds.st | None -> None in
           (match doc_only_violations ~quest ~self_node:node
              ~node_state_of ~allow_protected:fl.allow_protected touched with
            | Ok () -> ()
            | Error (code, bad_paths) when code = Names.e_doc_only_node ->
                err Names.e_doc_only_node
                  (`Assoc [("commit", json_str full);
                           ("paths", `List (List.map json_str bad_paths))])
                  "Research and explore nodes may only modify docs/ paths." 1
            | Error (_, bad_paths) ->
                err Names.e_protected_file
                  (`Assoc [("commit", json_str full);
                           ("paths", `List (List.map json_str bad_paths))])
                  "Commit edits protected file(s); pass --allow-protected if intentional." 1);
           let qj_path = quest_json_path quest in
           if (not fl.allow_protected) && List.mem qj_path touched then
             (match Quest_spec.json_diff_violations ~quest ~self_node:node ~node_state_of
                ~before_json:(git_show (full ^ "^") qj_path)
                ~after_json:(git_show full qj_path) with
              | Ok () -> ()
              | Error bad_paths ->
                  err Names.e_protected_file
                    (`Assoc [("commit", json_str full);
                             ("paths", `List (List.map json_str bad_paths))])
                    "Research/Explore edits to quest.json may only modify non-self todo node entries; pass --allow-protected if intentional." 1)
       | Code | Direct | Human_gate | Human_actor ->
           let bad_prot = protected_violations ~quest ~node ~allow_protected:fl.allow_protected touched in
           let bad_ctx =
             if (not fl.allow_protected) && List.mem Layout.repo_context_file touched then
               (match Context_spec.context_diff_violations
                  ~before_json:(git_show (full ^ "^") Layout.repo_context_file)
                  ~after_json:(git_show full Layout.repo_context_file) with
                | Ok () -> []
                | Error paths -> paths)
             else [] in
           let all_bad = bad_prot @ bad_ctx in
           if all_bad <> [] then
             err Names.e_protected_file
               (`Assoc [("commit", json_str full);
                        ("paths", `List (List.map json_str all_bad))])
               "Commit edits protected file(s); pass --allow-protected if intentional." 1;
           (* chapters.1: 0-token deterministic pre-grade filter on handoff *)
           if s.node_kind = Code && not fl.allow_protected then
             (match git_show full (quest_json_path quest) with
              | Some raw ->
                  (match Quest_spec.parse_string raw with
                   | Ok spec ->
                       (match Quest_spec.find_node spec node with
                        | Some node_spec ->
                            let ctx_opt =
                              match git_show full Layout.repo_context_file with
                              | Some craw -> Result.to_option (Context_spec.parse_string craw)
                              | None -> None in
                            let domains =
                              match git_show full Layout.manifest_file with
                              | Some braw ->
                                  (match Backpack.parse braw with Ok cfg -> cfg.Backpack.domains | Error _ -> [])
                              | None -> [] in
                            let ctx = {
                              Chapter.rc_today = Config.today_ymd ();
                              rc_lifecycle = None;
                              rc_domains = domains;
                              rc_context = ctx_opt;
                              rc_quest = spec;
                              rc_bp3_in_bp3 = (repo_mode () = "self");
                              rc_map_owns = [];
                              rc_landed_nodes = [];
                              rc_file_exists = None;
                              rc_map_has_preflight = None;
                              rc_resolve_dep = None;
                              rc_execution_gates = None;
                            } in
                            let pre_findings =
                              Chapter.check_pre_grade ~changed_files:touched ~node_spec ~ctx in
                            if Chapter.has_blocking pre_findings then
                              err Names.e_invalid_spec
                                (`Assoc [
                                  ("commit", json_str full);
                                  ("findings", `List (List.map Chapter.finding_to_json pre_findings));
                                ])
                                "Pre-grade chapter check failed; resolve blocking findings (or pass --allow-protected if intentional) before handoff." 1
                        | None -> ())
                   | Error _ -> ())
              | None -> ()));
      let skip_verify_audit_opt =
        if not fl.skip_verify then begin
          if fl.skip_verify_map <> None || fl.skip_verify_reason <> None then
            usage "--skip-verify-map and --skip-verify-reason require --skip-verify";
          None
        end else begin
          if s.node_kind <> Code then
            usage "--skip-verify is only valid on code node handoff";
          let auth_ok =
            match id.decider with
            | Human | Human_lgtm_from_llm_session -> true
            | Agent | Human_approved_llm_yolo -> false in
          if not auth_ok then
            err Names.e_human_required
              (`Assoc [ ("quest", json_str quest); ("node", json_str node); ("edge", json_str "handoff") ])
              "Bypassing full-suite grading requires explicit owner authorization (BP3_DECIDER=human or BP3_DECIDER=human-lgtm-from-llm-session)." 1;
          let sv_reason =
            match fl.skip_verify_reason with
            | Some r when String.trim r <> "" -> String.trim r
            | _ -> usage "--skip-verify requires non-empty --skip-verify-reason" in
          let sv_map =
            match fl.skip_verify_map with
            | Some m when String.trim m <> "" ->
                let m = String.trim m in
                check_slug m;
                m
            | _ -> usage "--skip-verify requires --skip-verify-map <slug>" in
          let map_rel = Filename.concat (Filename.concat Layout.maps_dir sv_map) Layout.map_file in
          let map_raw_opt =
            match git_show full map_rel with
            | Some _ as hit -> hit
            | None ->
                let p1 = Filename.concat (current_root ()) map_rel in
                if Sys.file_exists p1 && not (Sys.is_directory p1) then Some (read_file_or p1 "")
                else
                  let p2 = Filename.concat (Worktree.main_root ()) map_rel in
                  if Sys.file_exists p2 && not (Sys.is_directory p2) then Some (read_file_or p2 "")
                  else None in
          let map_raw =
            match map_raw_opt with
            | Some raw -> raw
            | None -> not_found "map" sv_map in
          (match Quest_spec.enclosing_map_entry_of_json ~quest map_raw with
           | Some _ -> ()
           | None ->
               err Names.e_illegal_edge
                 (`Assoc [ ("quest", json_str quest); ("map", json_str sv_map); ("node", json_str node) ])
                 ("Quest " ^ quest ^ " is not a member of map " ^ sv_map
                  ^ "; --skip-verify is strictly scoped to the named map.") 1);
          Some { Store.sva_map = sv_map; sva_reason = sv_reason; sva_auth = decider_to_string id.decider }
        end in
      let sv_extra =
        match skip_verify_audit_opt with
        | Some sv -> skip_verify_json_fields sv
        | None -> [] in
      let outcome_opt =
        if s.node_kind = Explore then
          (match fl.outcome with
           | Some o -> Some o
           | None -> usage "--outcome is required for explore handoff (hit, missed, or inconclusive)")
        else None in
      let ns_base = { s with bound = Some full; has_bound = true; last_commit = Some full;
                      grade_ok = false; verify_ok = false;
                      explore_outcome = (match outcome_opt with Some _ -> outcome_opt | None -> s.explore_outcome) } in
      let handoff_session_extra =
        match Db.getenv_opt "PI_SESSION_ID" with
        | Some raw ->
            (match Hooks.sanitize_session_id raw with
             | Some sid -> [("session_id", json_str sid)]
             | None -> [])
        | None -> [] in
      let history = Review.events quest node in
      let policy = Review.resolve_review nrow s ~commit:full history in
      (* Only an approved skip can bypass review. An unavailable policy
         still permits inspection, never a fallback to the candidate plan. *)
      let untrusted errors = None,`Assoc ["untrusted_policy",Review.strings errors] in
      let skip, basis = match policy with
        | Ok (Review (_,r)) ->
            (match Review.gate_command r with
             | Ok command -> None,Review.basis r command
             | Error errors -> untrusted errors)
        | Ok (Skip k) -> Some k,`Null
        | Error errors when s.node_kind = Code -> untrusted errors
        | Error errors -> unwrap_cli_result (Review.untrusted errors) in
      let handoff_extra =
        ["review_basis",basis] @
        (match outcome_opt with Some o -> [("outcome", json_str o)] | None -> [])
        @ handoff_session_extra
        @ sv_extra in
      let handoff_res_extra =
        (if s.node_kind = Explore then [("explore", explore_json ns_base)] else [])
        @ sv_extra in
      begin match skip with
      | Some knobs ->
        if knobs.auto_land then
          land_and_advance ~from_state:s.st ~ns:ns_base ~edge ~verdict:None
            ~extra:handoff_extra ~result_extra:handoff_res_extra ()
        else begin
          let ns = { ns_base with st = "approved" } in
          let event = mk_event ~edge ~from:s.st ~to_:"approved" ~cycle:s.cycle
            ~commit:(Some full) ~verdict:None ~reason ~id ~extra:handoff_extra () in
          (match finish ns event with
           | `Assoc fs when handoff_res_extra <> [] -> `Assoc (fs @ handoff_res_extra)
           | other -> other)
        end
      | None ->
        let has_stacked_sibling =
          list_nodes quest
          |> List.exists (fun other ->
                 other <> node
                 && match fold_node quest other with
                    | Some (_, ds, _) -> ds.st = "handed_off"
                    | None -> false) in
        let extra_warnings = if has_stacked_sibling then [ "W_STACKED_HANDOFF" ] else [] in
        let ns = { ns_base with st = "handed_off" } in
        let event = mk_event ~edge ~from:s.st ~to_:"handed_off" ~cycle:s.cycle
          ~commit:(Some full) ~verdict:None ~reason ~id ~extra:handoff_extra () in
        let base_json =
          match finish ~extra_warnings ns event with
          | `Assoc fs when sv_extra <> [] -> `Assoc (fs @ sv_extra)
          | other -> other in
        if not fl.prepare_grades then base_json
        else
          let attempt = Option.value fl.attempt ~default:1 in
          let prep = Review.run ~quest ~node ~attempt ~id ~expect_seq:(Some (expect_seq+1)) in
          match base_json with
          | `Assoc fs -> `Assoc (fs @ ["grade_prep",prep])
          | other -> other
      end
  | "iterate" ->
      if s.node_kind <> Explore || s.st <> "todo" then illegal_for s.node_kind s.st edge;
      (match s.explore_max_iterations with
       | Some cap when s.explore_iterations >= cap ->
           err Names.e_explore_bound
             (`Assoc [("quest", json_str quest); ("node", json_str node);
                      ("iterations", `Int s.explore_iterations);
                      ("max_iterations", `Int cap)])
             "Explore iteration cap reached; write REPORT.md and close with handoff --outcome hit|missed|inconclusive." 1
       | _ -> ());
      let ns = { s with explore_iterations = s.explore_iterations + 1 } in
      let event = mk_event ~edge ~from:s.st ~to_:s.st ~cycle:s.cycle
        ~commit:s.last_commit ~verdict:None ~reason ~id () in
      ignore (append_node_event ~quest ~node ~expect_seq ~next_state:ns.st ~next_cycle:ns.cycle
                ?next_last_commit:ns.last_commit ~event ());
      with_warnings id true [("ok", `Bool true); ("quest", json_str quest);
        ("node", json_str node); ("kind", json_str (node_kind_to_string ns.node_kind));
        ("state", json_str ns.st); ("cycle", `Int ns.cycle);
        ("explore", explore_json ns);
        ("legal_edges", `List (List.map json_str (legal_edges_for ns.node_kind ns.st)))]
  | "approve" ->
      if (s.node_kind <> Human_gate && s.node_kind <> Human_actor) || s.st <> "todo" then
        illegal_for s.node_kind s.st edge;
      let decider_str = match s.node_kind, id.decider with
        | (Human_gate | Human_actor), (Human | Human_lgtm_from_llm_session) ->
            decider_to_string id.decider
        | Human_gate, Human_approved_llm_yolo -> decider_to_string Human_approved_llm_yolo
        | Human_actor, (Human_approved_llm_yolo | Agent) ->
            err Names.e_human_required (`Assoc [("quest", json_str quest); ("node", json_str node); ("kind", json_str "human-actor")])
              "Approving a human-actor requires BP3_DECIDER=human or BP3_DECIDER=human-lgtm-from-llm-session (after explicit owner LGTM in-session; human-approved-llm-yolo is refused)." 1
        | Human_gate, Agent ->
            err Names.e_human_required (`Assoc [("quest", json_str quest); ("node", json_str node)])
              "Approving a human-gate requires BP3_DECIDER=human, BP3_DECIDER=human-lgtm-from-llm-session (after explicit owner LGTM in-session), or BP3_DECIDER=human-approved-llm-yolo under /induct." 1
        | (Code | Direct | Research | Explore), _ ->
            illegal_for s.node_kind s.st edge in
      let blocked_by = List.filter (fun d -> not (quest_dep_satisfied d)) deps in
      if blocked_by <> [] then
        err Names.e_dependency (`Assoc [("blocked_by", `List (List.map json_str blocked_by))])
          "Dependencies are not landed yet." 1;
      let node_deps = (match fold_node quest node with
        | Some (_, _, text) -> deps_of_text text | None -> []) in
      let node_blocked = List.filter (fun d ->
        match fold_node quest d with
        | Some (_, ds, _) -> ds.st <> "landed" && ds.st <> "deleted"
        | None -> true) node_deps in
      if node_blocked <> [] then
        err Names.e_dependency (`Assoc [("blocked_by", `List (List.map json_str node_blocked))])
          "Node deps are not landed yet." 1;
      (match fl.expect_seq with
       | Some exp when exp <> expect_seq ->
           err Names.e_stale_world
             (`Assoc [("quest", json_str quest); ("node", json_str node);
                      ("expected_seq", `Int exp); ("actual_seq", `Int expect_seq)])
             "Node state advanced since --show; re-run bp3 q approve --show and retry." 1
       | _ -> ());
      let (_, git_root, head_commit) = approval_target_context quest in
      (match fl.commit with
       | Some raw ->
           let resolved = Store.resolve_commit_in ~root:git_root raw in
           (match resolved, head_commit with
            | Some r, Some hc when r = hc -> ()
            | _ ->
                err Names.e_commit_mismatch
                  (`Assoc [("quest", json_str quest); ("node", json_str node);
                           ("commit", json_str raw);
                           ("resolved", opt_str resolved);
                           ("head_commit", opt_str head_commit)])
                  "Commit does not match target HEAD; re-run bp3 q approve --show and retry." 1)
       | None -> ());
      unwrap_cli_result (Review.authorize_approval nrow s head_commit |> Review.trust);
      let commit_extra =
        match head_commit with
        | Some c -> [("approved_commit", json_str c)]
        | None -> [] in
      let ns = { s with bound = None; has_bound = false; last_commit = None;
                        approved_decider = Some decider_str; approved_reason = reason } in
      land_and_advance ~from_state:s.st ~ns ~edge ~verdict:None
        ~extra:([("decider", json_str decider_str)] @ commit_extra)
        ~result_extra:([("decider", json_str decider_str)] @ commit_extra) ()
  | "grade" ->
      unwrap_cli_result (grade_result ~quest ~node ~row:nrow ~s ~node_text ~reason ~id fl)
  | "land" ->
      if s.st <> "approved" then illegal_for s.node_kind s.st edge;
      (match fl.commit with
       | Some c ->
           let rc = (match resolve_commit c with Some f -> f | None -> c) in
           let bound = (match s.bound with Some b -> b | None -> "") in
           if rc <> bound then
             err Names.e_commit_mismatch (`Assoc [("commit", json_str c)])
               "Verdict must bind the exact current commit." 1
       | None -> ());
      land_and_advance ~from_state:s.st ~ns:s ~edge ~verdict:None ()
  | "block" ->
      if not (List.mem s.st ["todo"; "handed_off"; "approved"]) then illegal_for s.node_kind s.st edge;
      let checkpoint = if worktree_dirty () then Some (make_checkpoint ()) else None in
      let ns = { s with st = "blocked"; blocked_reason = reason;
                 blocked_checkpoint = checkpoint; blocked_since = now_ts ();
                 blocked_by_cycle_cap = false } in
      let event = mk_event ~edge ~from:s.st ~to_:"blocked" ~cycle:s.cycle
        ~commit:s.last_commit ~verdict:None ~reason ~id ?checkpoint
        ~extra:[("block_kind", json_str "manual")] () in
      let base = finish ns event in
      let (_, eff_cap, next_esc) = cap_info_of_base ~base_cap:knobs.max_cycles ns in
      (match base with
       | `Assoc fs ->
           `Assoc (fs @ [("human_action_required", `Bool true);
                         ("block_kind", json_str "manual");
                         ("cycle_cap", `Int eff_cap);
                         ("next_escalation_cycle", opt_int next_esc)])
       | o -> o)
  | "resume" ->
      if s.st <> "blocked" then illegal_for s.node_kind s.st edge;
      if not id.decider_human then
        err Names.e_human_required (`Assoc [("quest", json_str quest); ("node", json_str node)])
          "Resume requires a human decision (BP3_DECIDER=human)." 1;
      let resume_commit =
        match fl.commit with
        | None -> None
        | Some raw ->
            (match resolve_commit raw with
             | Some full -> Some full
             | None -> not_found "commit" raw) in
      let ncyc = if s.has_bound then s.cycle + 1 else s.cycle in
      let was_cap_block = s.blocked_by_cycle_cap in
      let new_cap_resumes = if was_cap_block then s.cycle_cap_resumes + 1 else s.cycle_cap_resumes in
      let ns = { s with st = "todo"; cycle = ncyc; bound = None; has_bound = false;
                 grade_ok = false; verify_ok = false;
                 blocked_by_cycle_cap = false; cycle_cap_resumes = new_cap_resumes } in
      let (_, new_eff_cap, next_esc) = cap_info_of_base ~base_cap:knobs.max_cycles ns in
      let resume_extra =
        if was_cap_block then
          [ ("cap_resumed", `Bool true); ("cycle_cap", `Int new_eff_cap) ]
        else [] in
      let event = mk_event ~edge ~from:s.st ~to_:"todo" ~cycle:ncyc
        ~commit:resume_commit ~verdict:None ~reason ~id
        ~extra:(resume_extra @ (match resume_commit with Some c -> [("review_revision", json_str c)] | None -> [])) () in
      let base = finish ns event in
      let cap_out = [ ("cycle_cap", `Int new_eff_cap); ("next_escalation_cycle", opt_int next_esc) ] in
      let commit_out = match resume_commit with Some c -> [ ("resume_commit", json_str c) ] | None -> [] in
      (match base with
       | `Assoc fs -> `Assoc (fs @ cap_out @ commit_out)
       | o -> o)
  | _ -> usage ("unknown edge: " ^ edge)

(* ---------- diagram (mvp.4) ---------- *)
(* Read-only: renders the quest_view rollup snapshot at
   call time and writes no ledger line. ascii/mermaid print
   raw text; json prints the same facts as a verdict. *)
let parse_diagram_flags ?(stdout_is_tty = Db.stdout_is_tty ()) args =
  let rec loop fmt_opt args =
    match Db.split_opt_value "--format" args with
    | Some (Error msg) -> usage msg
    | Some (Ok (v, rest)) ->
        if fmt_opt <> None then usage "duplicate flag --format";
        loop (Some v) rest
    | None -> (
        match args with
        | [] ->
            (match
               Db.resolve_format ~default_tty:"ascii" ~default_pipe:"ascii"
                 ~allowed:[ "ascii"; "mermaid"; "json" ] ~stdout_is_tty fmt_opt
             with
             | Ok fmt -> fmt
             | Error msg -> usage msg)
        | f :: _ when String.length f >= 2 && f.[0] = '-' && f.[1] = '-' ->
            (match String.index_opt f '=' with
             | Some _ -> usage ("unknown flag form: " ^ f)
             | None -> usage ("unknown flag: " ^ f))
        | stray :: _ -> usage ("stray positional: " ^ stray)) in
  loop None args

let do_diagram quest tail =
  check_slug quest;
  let fmt = parse_diagram_flags tail in
  let (view, _, _, _) = quest_view quest in
  let fields = match view with `Assoc fs -> fs | _ -> [] in
  let generated_at = now_ts () in
  (match fmt with
   | "ascii" -> print_string (emit_ascii fields generated_at)
   | "mermaid" -> print_string (emit_mermaid fields generated_at)
   | _ ->
       print_verdict ~fmt:"json" (`Assoc [
         ("ok", `Bool true); ("quest", json_str quest);
         ("format", json_str "json");
         ("generated_at", json_str generated_at);
         ("rollup", json_str (dstr fields "rollup"));
         ("nodes", `List (dlist fields "nodes"));
         ("deps", `List (List.map (fun (d, n) ->
            `Assoc [("from", json_str d); ("to", json_str n)])
            (diagram_deps (diagram_nodes fields))));
         ("ready_set_waves", `List (dlist fields "ready_set_waves"));
         ("ready", `List (dlist fields "ready"));
         ("starved", `List (dlist fields "starved"));
         ("diagram_ascii", json_str (emit_ascii fields generated_at));
         ("diagram_mermaid", json_str (emit_mermaid fields generated_at));
       ]));
  0

(* ---------- main dispatch ---------- *)
(* icebox door: bp3 q icebox r [term...] | r <slug> (read-only) *)
let do_icebox = function
  | verb_raw :: rest when is_verb verb_raw ->
      if normalize_verb verb_raw <> "r" then usage "icebox door is read-only: only r";
      let (terms, fl) = split_flags rest in
      reject_approve_flags fl;
      let entries = list_icebox_entries () in
      let exact_match =
        match terms with
        | [ slug ] -> List.find_opt (fun e -> e.slug = slug) entries
        | _ -> None in
      (match exact_match with
       | Some e ->
           ignore (resolve_q_fmt ~default_tty:"table" ~default_pipe:"json"
                     ~allowed:[ "json"; "table"; "tree" ] fl);
           print_string e.text; 0
       | None ->
           let fmt =
             resolve_q_fmt ~default_tty:"table" ~default_pipe:"json"
               ~allowed:[ "json"; "table"; "tree"; "list" ] fl in
           let hits = List.filter (fun e -> icebox_matches e terms) entries in
           if fmt = "list" then (
             print_string (Db.format_list (List.map (fun e -> e.slug) hits)); 0
           ) else (
             print_verdict ~fmt ~skip_version_check:fl.fast (`Assoc [("ok", `Bool true);
               ("entries", `List (List.map icebox_entry_json hits))]); 0
           ))
  | _ -> usage "icebox door verbs are r"

(* ---------- help (docstrings beside dispatch; Node 4) ---------- *)
let help_q = "bp3 q - quest/node state. Doors:\n\
  bp3 q c|r|d ...              quest door (create, read, delete)\n\
  bp3 q approve [<q> [<n>]]    compact owner approval (--show or --expect-seq/--commit --reason)\n\
  bp3 q <quest> c|r|u|d ...    node door for one quest\n\
  bp3 q <quest> n <node> r     read one node (canonical nested address)\n\
  bp3 q <quest> n <node> e <edge> [flags]   take one node's edge (canonical nested address)\n\
  bp3 q <quest> n <node> prepare-grades --attempt N   reserve a fresh review of a handed-off commit\n\
  bp3 q <quest> n <node> " ^ Names.verb_brief ^ " [" ^ Names.flag_desk ^ " <path>] [" ^ Names.flag_role ^ " correctness|craft|red-chair]   the grader's cold brief for a handed_off node, rendered from the bound commit\n\
  bp3 q <quest> diagram ...    generated quest diagram from the live rollup (mvp.4)\n\
  bp3 q <quest> metrics r|scrape   what each grade and author cycle cost (metric-collectors)\n\
  bp3 q icebox r [term...]     search frozen icebox entries (read-only)\n\
  bp3 harness desk <verb> ...  desks (machine-local); bp3 worktree is its documented alias\n\
  bp3 config [--format ...]    read-only view of machine-local bp3 config (<git-common-dir>/bp3/)\n\
  bp3 warden [<quest>] [...]   two-layer deterministic plug audit (git + session traces, read-only)\n\
  bp3 q hooks                  harness hook emitter (fail-open)\n\
Run bp3 q <door> -h for that door's verbs, edges, and flags.\n"

let help_quest_door = "bp3 q <quest door> - verbs:\n\
  bp3 q c <quest> [--type <goal_type>] [--depends-on <a,b>] [--base <ref>]  create a quest\n\
  bp3 q c [<quest>] --file <quest.json> [--base <ref>] [--prepare-desk]     atomically initialize quest + nodes (+ optional quest desk)\n\
  bp3 q r [<quest>] [--format json|table|tree|list] [--fast]   list quests, or read one (--fast skips diff-tree & repo-wide version scan)\n\
  bp3 q d <quest> --reason <why>                               delete a quest\n\
Long forms: create, read, delete. Example: bp3 q c my-quest --type default\n"

let help_node_door = "bp3 q <quest> <node door> - verbs:\n\
  bp3 q <quest> c <node> [--type <node_type>] [--depends-on <a,b>]   create an node, deps name nodes in the same quest\n\
  bp3 q <quest> r [<node>] [--format json|table|tree] [--fast]  read the quest, or one node (--fast skips diff-tree & repo-wide version scan)\n\
  bp3 q <quest> u <node> <edge> [flags]                         take an FSM edge (see u -h)\n\
  bp3 q <quest> d <node> --reason <why>                         delete an node\n\
  bp3 q <quest> dep <node> --depends-on <a,b> --reason <why>    redeclare an node's deps (mutable-but-logged)\n\
  bp3 q <quest> approve <node> --reason <why>                   short alias for n <node> e approve (see approve -h)\n\
  bp3 q <quest> diagram [--format ascii|mermaid|json]          generated diagram from the live rollup (see diagram -h)\n\
  bp3 q <quest> scratchpad add|resolve|read [...]              SQLite-backed quest scratchpad (see scratchpad -h)\n\
Long forms: create, read, update, delete. Example: bp3 q my-quest r node-1\n"

let help_dep = "bp3 q <quest> dep <node> - redeclare an node's node deps (mvp.3):\n\
  bp3 q <quest> dep <node> --depends-on <a,b> --reason <why>   set deps; --depends-on \"\" clears them\n\
  Deps name nodes in the same quest, are read back from the node ledger, and a cycle refuses at write time (E_DEP_CYCLE) naming the cycle. The dep line is logged with the node state and cycle, so a mid-flight edit stays on the record.\n\
Example: bp3 q my-quest dep node-2 --depends-on node-1 --reason \"needs node-1 first\"\n"

let help_approve = "bp3 q approve [<quest> [<node>]] / bp3 q <quest> approve <node> - compact human approval:\n\
  bp3 q approve [<quest> [<node>]] --show [--format json|table]\n\
  bp3 q approve [<quest> [<node>]] [--expect-seq <n>] [--commit <sha>] --reason <why> [--format json|table|tree]\n\
  bp3 q <quest> approve <node> [--expect-seq <n>] [--commit <sha>] --reason <why> [--format json|table|tree]\n\
  Auto-resolves the sole ready todo human-actor or human-gate node when <quest>/<node> are omitted.\n\
  Deciders:\n\
    BP3_DECIDER=human                        direct owner terminal sign-off (human-gate & human-actor)\n\
    BP3_DECIDER=human-lgtm-from-llm-session  agent-recorded approval ONLY after explicit owner LGTM in-session (human-gate & human-actor; never autonomous)\n\
    BP3_DECIDER=human-approved-llm-yolo      autonomous /induct decision (human-gate only; refused on human-actor)\n\
Example: BP3_DECIDER=human bp3 q approve --expect-seq 1 --commit abc1234 --reason \"verified live\"\n"

let help_diagram = "bp3 q <quest> diagram - generated quest diagram from the live rollup (mvp.4):\n\
  bp3 q <quest> diagram [--format ascii|mermaid|json]   emit the diagram (default ascii)\n\
  Nodes carry state and cycle (landed nodes carry node_fin), deps are drawn once, todo nodes are grouped into ready-set waves, and a blocked node names the dependents it starves. Output is generated at call time from live state; its header carries the rollup timestamp (generated_at). ascii suits terminals and records, mermaid suits rendered docs, json carries the same facts plus both texts for diffing.\n\
Example: bp3 q my-quest diagram --format mermaid\n"

(* ---------- metrics door (metric-collectors sink.1) ---------- *)
let do_metrics quest tail =
  check_slug quest;
  if fold_quest quest = None then not_found "quest" quest;
  (* --claude-dir, --pi-dir, and --agy-dir each replace their own default set *)
  let rec dirs (cl, pi, agy) = function
    | [] -> (List.rev cl, List.rev pi, List.rev agy)
    | "--claude-dir" :: d :: rest -> dirs (d :: cl, pi, agy) rest
    | "--pi-dir" :: d :: rest -> dirs (cl, d :: pi, agy) rest
    | "--agy-dir" :: d :: rest -> dirs (cl, pi, d :: agy) rest
    | [ ("--claude-dir" | "--pi-dir" | "--agy-dir") as f ] -> usage (f ^ " needs a value")
    | f :: _ -> usage ("unknown metrics scrape argument: " ^ f) in
  match tail with
  | [ ("r" | "read") ] -> print_verdict ~fmt:"json" (Metrics_io.view quest); 0
  | "scrape" :: rest ->
      let (cl, pi, agy) = dirs ([], [], []) rest in
      let (v, rc) = Metrics_io.scrape_view quest ~dirs:cl ~pi_dirs:pi ~agy_dirs:agy () in
      print_verdict ~fmt:"json" v; rc
  | _ -> usage "metrics verbs are r and scrape"

let help_metrics = "bp3 q <quest> metrics - what each grade and author cycle cost (metric-collectors):\n\
  bp3 q <quest> metrics r                              samples per node, cycle, and kind (grade, author)\n\
  bp3 q <quest> metrics scrape [--claude-dir <dir>]... [--pi-dir <dir>]... [--agy-dir <dir>]...   collect from Claude Code, pi, and agy transcripts; idempotent\n\
  Samples live in bp3.sqlite (GENERATED, written only here); a second scrape writes nothing new. Without --claude-dir, scrape reads ~/.claude/projects/<this repo's dir and its desks>; without --pi-dir, ~/.pi/agent/sessions/<the same, by pi's naming>; without --agy-dir, ~/.gemini/antigravity-cli/brain. A pi or agy grade has no harness report: one whose usage adds up counts as self_checked. Exit 1 when a number could not be checked and was not written: a grade transcript that disagrees with the harness report or fails its self-check (mismatched), or an author window holding a usage-less line (author_bad_usage).\n\
Example: bp3 q my-quest metrics scrape && bp3 q my-quest metrics r\n"

(* ---------- scratchpad door (quest-scratchpad cli.1, Ticket #13) ---------- *)
let help_scratchpad = "bp3 q <quest> scratchpad - quest-scoped SQLite scratchpad:\n\
  bp3 q <quest> scratchpad add [--node <node>] [--kind fact|gotcha|handoff|todo|decision] [--key <k>]\n\
    [--refs <a,b>] [--ref <p>]... [--author <id>] (--body <text> | --json <json|@->)\n\
  bp3 q <quest> scratchpad resolve (--key <k> | --id <id>) [--reason <text>] [--author <id>]\n\
  bp3 q <quest> scratchpad read [--active] [--node <node>] [--kind <kind>] [--format json|md]\n\
  Stored in bp3.sqlite scratchpad_entries (shared across desks, never committed,\n\
  never leaked into cold-grader briefs). Unresolved gotcha entries surface in bp3 warden.\n\
Example: bp3 q my-quest scratchpad add --kind gotcha --key mac-symlink --body \"use canon_path_deep\"\n"

let default_author_of (id : Store.identity) =
  match id.run_id with
  | Some r when r <> "" -> id.harness ^ ":" ^ r
  | _ -> id.harness

let split_refs_csv s =
  String.split_on_char ',' s
  |> List.filter_map (fun part ->
         let t = String.trim part in
         if t = "" then None else Some t)

let handle_scratchpad_err = function
  | `Usage msg -> usage msg
  | `Not_found msg ->
      err Names.e_not_found (`Assoc [("detail", json_str msg)]) msg 2
  | `Io msg ->
      err Names.e_io (`Assoc [("detail", json_str msg)]) ("Scratchpad I/O error: " ^ msg) 1

let do_scratchpad quest tail id =
  match tail with
  | [] -> print_string help_scratchpad; 0
  | h :: _ when is_help h -> print_string help_scratchpad; 0
  | sub :: rest ->
      if List.exists is_help rest then (print_string help_scratchpad; 0)
      else begin
        check_slug quest;
        match sub with
        | "add" ->
            let rec parse node kind_opt key_opt refs author_opt body_opt json_opt = function
              | [] -> (node, kind_opt, key_opt, List.rev refs, author_opt, body_opt, json_opt)
              | "--node" :: v :: tl -> parse (Some v) kind_opt key_opt refs author_opt body_opt json_opt tl
              | "--kind" :: v :: tl ->
                  (match Scratchpad.kind_of_string v with
                   | Some k -> parse node (Some k) key_opt refs author_opt body_opt json_opt tl
                   | None -> usage ("--kind must be one of fact, gotcha, handoff, todo, decision: " ^ v))
              | "--key" :: v :: tl -> parse node kind_opt (Some v) refs author_opt body_opt json_opt tl
              | "--refs" :: v :: tl ->
                  let added = List.rev_append (split_refs_csv v) refs in
                  parse node kind_opt key_opt added author_opt body_opt json_opt tl
              | "--ref" :: v :: tl ->
                  let added = List.rev_append (split_refs_csv v) refs in
                  parse node kind_opt key_opt added author_opt body_opt json_opt tl
              | "--author" :: v :: tl -> parse node kind_opt key_opt refs (Some v) body_opt json_opt tl
              | "--body" :: v :: tl ->
                  if body_opt <> None then usage "duplicate flag --body";
                  parse node kind_opt key_opt refs author_opt (Some v) json_opt tl
              | "--json" :: v :: tl ->
                  if json_opt <> None then usage "duplicate flag --json";
                  parse node kind_opt key_opt refs author_opt body_opt (Some v) tl
              | [ ("--node" | "--kind" | "--key" | "--refs" | "--ref" | "--author" | "--body" | "--json") as f ] ->
                  usage (f ^ " needs a value")
              | f :: _ -> usage ("unknown scratchpad add argument: " ^ f) in
            let (node_opt, kind_opt, key_opt, refs, author_opt, body_opt, json_opt) =
              parse None None None [] None None None rest in
            let (kind, node, key, body, final_refs, author) =
              match body_opt, json_opt with
              | Some _, Some _ -> usage "pass either --body or --json, not both"
              | None, None -> usage "scratchpad add requires --body <text> or --json <json|@->"
              | Some b, None ->
                  let k = Option.value kind_opt ~default:Scratchpad.Fact in
                  let n = Option.value node_opt ~default:"" in
                  let a = Option.value author_opt ~default:(default_author_of id) in
                  (k, n, key_opt, b, refs, a)
              | None, Some jarg ->
                  let raw =
                    if jarg = "@-" || jarg = "-" then In_channel.input_all stdin
                    else jarg in
                  (match Scratchpad.parse_add_json raw with
                   | Error msg -> usage msg
                   | Ok s ->
                       let k = Option.value kind_opt ~default:s.as_kind in
                       let n = Option.value node_opt ~default:s.as_node in
                       let ky = match key_opt with Some _ as x -> x | None -> s.as_key in
                       let a = match author_opt with
                         | Some x -> x
                         | None -> Option.value s.as_author ~default:(default_author_of id) in
                       (k, n, ky, s.as_body, s.as_refs @ refs, a)) in
            (match Scratchpad_io.add ~quest ~node ~author ~kind ~key ~body ~refs:final_refs with
             | Error e -> handle_scratchpad_err e
             | Ok entry ->
                 print_verdict ~fmt:"json"
                   (`Assoc [ ("ok", `Bool true); ("quest", json_str quest); ("entry", Scratchpad.entry_to_json entry) ]);
                 0)
        | "resolve" ->
            let rec parse key_opt id_opt reason_opt author_opt = function
              | [] -> (key_opt, id_opt, reason_opt, author_opt)
              | "--key" :: v :: tl ->
                  if key_opt <> None then usage "duplicate flag --key";
                  parse (Some v) id_opt reason_opt author_opt tl
              | "--id" :: v :: tl ->
                  if id_opt <> None then usage "duplicate flag --id";
                  parse key_opt (Some v) reason_opt author_opt tl
              | "--reason" :: v :: tl ->
                  if reason_opt <> None then usage "duplicate flag --reason";
                  parse key_opt id_opt (Some v) author_opt tl
              | "--author" :: v :: tl -> parse key_opt id_opt reason_opt (Some v) tl
              | [ ("--key" | "--id" | "--reason" | "--author") as f ] -> usage (f ^ " needs a value")
              | f :: _ -> usage ("unknown scratchpad resolve argument: " ^ f) in
            let (key, target_id, reason, author_opt) = parse None None None None rest in
            let author = Option.value author_opt ~default:(default_author_of id) in
            (match Scratchpad_io.resolve ~quest ~key ~id:target_id ~author ~reason with
             | Error e -> handle_scratchpad_err e
             | Ok entry ->
                 print_verdict ~fmt:"json"
                   (`Assoc [ ("ok", `Bool true); ("quest", json_str quest); ("entry", Scratchpad.entry_to_json entry) ]);
                 0)
        | "read" ->
            let rec parse active_only node_opt kind_opt fmt_opt args =
              match Db.split_opt_value "--format" args with
              | Some (Error msg) -> usage msg
              | Some (Ok (v, tl)) ->
                  if fmt_opt <> None then usage "duplicate flag --format";
                  parse active_only node_opt kind_opt (Some v) tl
              | None -> (
                  match args with
                  | [] ->
                      (match
                         Db.resolve_format ~default_tty:"json" ~default_pipe:"json"
                           ~allowed:[ "json"; "md" ] ~stdout_is_tty:(Db.stdout_is_tty ()) fmt_opt
                       with
                       | Ok fmt -> (active_only, node_opt, kind_opt, fmt)
                       | Error msg -> usage msg)
                  | "--active" :: tl -> parse true node_opt kind_opt fmt_opt tl
                  | "--node" :: v :: tl -> parse active_only (Some v) kind_opt fmt_opt tl
                  | "--kind" :: v :: tl ->
                      (match Scratchpad.kind_of_string v with
                       | Some k -> parse active_only node_opt (Some k) fmt_opt tl
                       | None -> usage ("--kind must be one of fact, gotcha, handoff, todo, decision: " ^ v))
                  | [ ("--node" | "--kind") as f ] -> usage (f ^ " needs a value")
                  | f :: _ -> usage ("unknown scratchpad read argument: " ^ f)) in
            let (active_only, node, kind, fmt) = parse false None None None rest in
            let folded = Scratchpad_io.read_folded quest in
            let active = if active_only then Some true else None in
            let shown = Scratchpad.filter ?active ?node ?kind folded in
            if fmt = "md" then print_string (Scratchpad.read_to_md ~quest ~entries:shown)
            else print_verdict ~fmt:"json" (Scratchpad.read_to_json ~quest ~entries:shown);
            0
        | _ -> usage ("scratchpad subcommands are add, resolve, read (unknown: " ^ sub ^ ")")
      end

let help_update = "bp3 q <quest> u <node> <edge> - edges and their flags:\n\
  edges: handoff grade land approve iterate block resume\n\
  handoff --commit <sha> [--allow-protected] [--prepare-grades [--attempt N]] [--skip-verify --skip-verify-map <slug> --skip-verify-reason <why>] [--outcome hit|missed|inconclusive] --reason <why>    bind a clean commit\n\
  grade   --evidence FILE [--commit <sha>] [--verdict ship|needs_fix] [--verify-verdict pass|fail] [--mechanical] [--rule-ids a,b] [--release-desk <run_id>] --reason <why>   derive verdict from the prepared attempt; --release-desk requests cleanup only\n\
  land    --reason <why>                   land an approved node (land: manual plans)\n\
  approve --reason <why>                   approve a human-gate (human, human-lgtm-from-llm-session, or yolo) or human-actor (human or human-lgtm-from-llm-session); short alias: bp3 q <quest> approve <node> --reason <why>\n\
  iterate --note <what>                    record one explore iteration (refuses E_EXPLORE_BOUND at --max-iterations)\n\
  block   --reason <why>                   park for a human decision\n\
  resume  [--commit <sha>] --reason <why>  human only: unblock (optional baseline)\n\
Shared flags: --format json|table|tree, --target <name>, --kind code|direct|research|explore|human-gate|human-actor, --max-iterations <n>.\n\
Example: bp3 q my-quest u node-1 handoff --commit abc123 --prepare-grades --reason \"ready\"\n"

let help_harness = "bp3 harness - machine-local desks & statusline:\n\
  bp3 harness statusline [--format ansi|json] [--cwd <dir>] [--no-color]\n\
  bp3 harness desk <verb> ...   verbs: derive, create, inspect, remove, prepare, check, exit, release, land, list\n\
  bp3 harness desk prepare <quest> <node> --run <run-id> [--commit <sha>] [--path <dir>]\n\
  bp3 harness desk prepare --quest <quest> [--base <ref>]\n\
  bp3 harness desk prepare --map <slug> [--base <ref>]\n\
  bp3 harness desk prepare --draft <slug>\n\
  bp3 harness desk land --draft <slug> [--target <branch>]\n\
  bp3 harness desk release --map <slug> [--force]\n\
  bp3 harness desk release --draft <slug> [--force]\n\
  bp3 harness desk list [--quest <quest>] [--all] [--format json|table|list]\n\
Example: bp3 harness desk prepare --quest my-quest\n"

let prepare_map_desk ~root slug flags =
  let open Syntax.Result_syntax in
  let* base = Worktree.parse_opt_base_flag ~label:"prepare --map" flags in
  let refname = Option.value base ~default:"HEAD" in
  let* commit = Quest_map_io.resolve_commit_r refname in
  let* new_branch = Map_store.check_can_start ~root ~slug ~base:commit in
  let branch = Layout.map_branch slug in
  let* desk = Worktree.do_prepare_map ~base:commit slug in
  let allocation = if new_branch then Some commit else None in
  match Map_store.start_if_needed ~allocation ~root ~slug ~branch with
  | Ok () -> Ok desk
  | Error refusal ->
      let* tip = Map_store.fresh_tip ~root branch in
      if tip <> Some commit || Util.get_bool desk "existing" false then Error refusal
      else
        let* _ = Worktree.do_release_map slug false in
        if new_branch && not (git_ok ["update-ref"; "-d"; "refs/heads/" ^ branch; commit]) then
          cli_error Names.e_worktree desk "Map branch changed during cleanup" 1
        else Error refusal

let desk_path p =
  let full = Worktree.canon_best (Worktree.abs_path p) in
  String.split_on_char '/' full |> List.fold_left (fun path -> function
    | "" | "." -> path | ".." -> Filename.dirname path
    | part -> Filename.concat path part) "/"

let guard_raw_desk ~branch ~path ~quest =
  let open Syntax.Result_syntax in
  (* Slugs are lowercase ASCII. Reserve case aliases before the directory
     exists, including a nested checkout that would create its ancestors. *)
  (* mkdir_p uses the original spelling. A missing prefix before ".."
     would be created even though it disappears from the final path. *)
  let* () = match path with
    | Some p when List.mem ".." (String.split_on_char '/' (Worktree.canon_best (Worktree.abs_path p))) ->
        cli_usage "Cannot traverse an absent desk directory with .."
    | _ -> Ok () in
  let path_quest = Option.bind path (fun p ->
    let full = String.lowercase_ascii (desk_path p) in
    let parent = Filename.concat (Worktree.repo_desks_dir ()) Layout.quests_desks_subdir
      |> desk_path |> String.lowercase_ascii in
    let prefix = parent ^ "/" in
    if not (String.starts_with ~prefix full) then None else
    let start = String.length prefix in
    let stop = Option.value (String.index_from_opt full start '/') ~default:(String.length full) in
    let name = String.sub full start (stop-start) in
    if valid_slug name then Some name else None) in
  let branch_quest = Option.bind branch (fun b ->
    match String.split_on_char '/' (String.lowercase_ascii b) with
    | kind::q::_ when kind=Layout.work_branch_kind -> Some q
    | "bp3"::kind::q::_ when kind=Layout.node_ref_kind -> Some q
    | _ -> None) in
  let check acc quest =
    let* () = acc in
    let+ _ = Quest_map_io.terminal_preflight ~root:(current_root ())
      ~quest ~base:None ~request:`Bare in () in
  [quest;branch_quest;path_quest] |> List.filter_map Fun.id |> List.sort_uniq compare
  |> List.fold_left check (Ok ())

let guard_writer args =
  let open Syntax.Result_syntax in
  match args with
  | "create" :: path :: flags ->
      let* branch,_ = Worktree.parse_create_flags flags in
      guard_raw_desk ~branch ~path:(Some path) ~quest:None
  | "prepare" :: quest :: _ :: flags when valid_slug quest ->
      let* run,commit,path = Worktree.parse_prepare_flags flags in
      let* () = match run with
        | Some id when String.starts_with ~prefix:"quest-" id ->
            guard_raw_desk ~branch:None ~path:None ~quest:(Some (String.sub id 6 (String.length id-6)))
        | _ -> Ok () in
      let* () = match Option.bind run Worktree.load_record with
        | Some r when not r.r_detached ->
            guard_raw_desk ~branch:(Some r.r_ref) ~path:(Some r.r_path) ~quest:(Some r.r_quest)
        | _ -> Ok () in
      guard_raw_desk ~branch:None ~path ~quest:(if commit=None then Some quest else None)
  | _ -> Ok ()

let run_worktree_locked rest =
  match rest with
  | "prepare" :: "--quest" :: quest :: flags ->
      check_creatable quest;
      let root = current_root () in
      let base = unwrap_cli_result (Worktree.parse_opt_base_flag ~label:"prepare --quest" flags) in
      let v = match unwrap_cli_result (Quest_map_io.terminal_preflight ~root ~quest ~base ~request:`Desk) with
        | None ->
            let record_start = prepare_map_start ~quest base in
            let prep = unwrap_cli_result (Worktree.with_desk_lock (fun () ->
              Worktree.do_prepare_quest ?base quest)) in
            record_start ();
            prep
        | Some start ->
            let seed slug _ = Quest_map_io.not_ready slug "Initialize the terminal first" in
            let result = Quest_map_io.prepare_terminal ~root ~quest ~base ~request:`Desk
              ~seed ~desk:true start in
            unwrap_cli_result (match result with
              | Error e -> Error e
              | Ok None -> Quest_map_io.not_ready start.map "Missing terminal desk"
              | Ok (Some (row,dispatch)) ->
                  Ok (`Assoc (["ok",`Bool true;"dispatch",`Bool dispatch;"existing",`Bool (not dispatch)]
                              @ Worktree.record_json row))) in
      print_verdict ~fmt:"json" v;
      0
  | "prepare" :: "--map" :: slug :: flags when valid_slug slug ->
      let root = current_root () in
      let v = unwrap_cli_result (Map_store.with_promotion_lock ~root (fun () ->
        prepare_map_desk ~root slug flags)) in
      print_verdict ~fmt:"json" v;
      0
  | "list" :: lrest ->
      let (fmt, v) = Worktree.run_list lrest in
      (match fmt with
       | "table" -> print_string (Worktree.render_list_table v)
       | "list" -> print_string (Worktree.render_list_ids v)
       | _ -> print_verdict ~fmt:"json" v);
      0
  | _ ->
      unwrap_cli_result (guard_writer rest);
      let v = Worktree.run rest in
      print_verdict ~fmt:"json" v;
      0

let run_worktree_cmd rest =
  match rest with
  | "prepare" :: "--map" :: _ -> run_worktree_locked rest
  | ("create"|"prepare")::_ -> with_membership ~root:(current_root ()) (fun () -> run_worktree_locked rest)
  | _ -> run_worktree_locked rest

let do_harness = function
  | [] -> print_string help_harness; 0
  | h :: _ when is_help h -> print_string help_harness; 0
  | ("desk" | "d") :: (h :: _) when is_help h -> print_string help_harness; 0
  | ("desk" | "d") :: rest -> run_worktree_cmd rest
  | sub :: _ ->
      usage ("bp3 harness supports only: statusline | desk <derive|create|inspect|remove|prepare|check|exit|release|land|list> (unknown subcommand: " ^ sub ^ ")")

let help_icebox = "bp3 q icebox r - search frozen icebox entries (read-only):\n\
  bp3 q icebox r [term...] [--format json|table|tree|list]  list entries matching all terms\n\
  bp3 q icebox r <slug>                                     print one entry in full\n\
Example: bp3 q icebox r table completion\n"

let help_worktree = "bp3 worktree - documented alias of bp3 harness desk, machine-local desks, never ledgered:\n\
  verbs: derive, create, inspect, remove, prepare, check, exit, release, land, list\n\
  bp3 harness desk prepare <quest> <node> --run <run-id> [--commit <sha>] [--path <dir>]\n\
  bp3 harness desk prepare --draft <slug>\n\
  bp3 harness desk land --draft <slug> [--target <branch>]\n\
  bp3 harness desk list [--quest <quest>] [--all] [--format json|table|list]\n\
Example: bp3 harness desk prepare my-quest node-1 --run R1\n"

let help_warden = "bp3 warden - two-layer deterministic plug audit & full-session human log (read-only):\n\
  bp3 warden [<quest-or-map> | --session <id|latest>] [--last N|--all] [--no-sessions] [--format json|table]\n\
    [--dir <claude-dir>] [--pi-dir <pi-dir>] [--agy-dir <agy-dir>]\n\
  bp3 warden human-log (<quest-or-map> | --session <id|latest>) [--phase init|red-ink|induct|fin|standalone]\n\
    [--after-step N] [--limit N] [--format json|table] [--dir <claude-dir>] [--pi-dir <pi-dir>] [--agy-dir <agy-dir>]\n\
  bp3 warden query <session-id|latest> --around <step> [--window N] [--format json|table]\n\
    [--dir <claude-dir>] [--pi-dir <pi-dir>] [--agy-dir <agy-dir>]\n\
  With <quest-or-map>, audits that quest (including proposed quest.json) or map (docs/maps/<m>/map.json and red-ink sessions).\n\
  With --session <id|latest>, audits one standalone session (tool_retry_loop + context_bloat only).\n\
  With no target, runs repo checks plus the last N (default 5) unreviewed real quests; --all sweeps all.\n\
  Always read-only; exit 0 on clean read, exit 1 on slug conflict (E_CONFLICT), exit 2 on usage/not-found.\n\
Example: bp3 warden human-log --session latest --format table\n"

let valid_phases = [ "init"; "red-ink"; "induct"; "fin"; "standalone" ]

let not_found_session sid warnings =
  let ws = Metrics_io.dedup_warnings warnings in
  if ws = [] then not_found "session" sid
  else
    err Names.e_not_found
      (`Assoc [
         ("session", json_str sid);
         ("warnings", `List (List.map Metrics_io.transcript_warning_to_json ws));
       ])
      ("session not found: " ^ sid ^ " (one or more transcript directories were unreadable)")
      2

let resolve_warden_target_or_fail slug =
  check_slug slug;
  match Warden_io.resolve_target slug with
  | Ok target -> target
  | Error (`Ambiguous s) ->
      err Names.e_conflict
        (`Assoc [
           ("target", json_str s);
           ("quest_path", json_str (Layout.quests_root ^ "/" ^ s ^ "/" ^ Layout.quest_json_file));
           ("map_path", json_str (Layout.maps_dir ^ "/" ^ s ^ "/" ^ Layout.map_file));
         ])
        (Printf.sprintf "Target %S matches both a quest and a map; disambiguate slug collision." s)
        1
  | Error (`Not_found s) -> not_found "quest or map" s

let do_warden_human_log rest =
  if List.exists is_help rest then (print_string help_warden; 0)
  else
    let rec parse pos sid_opt phase_opt after_step_opt limit fmt_opt dirs pi_dirs agy_dirs args =
      match Db.split_opt_value "--format" args with
      | Some (Error msg) -> usage msg
      | Some (Ok (v, tl)) ->
          if fmt_opt <> None then usage "duplicate flag --format";
          parse pos sid_opt phase_opt after_step_opt limit (Some v) dirs pi_dirs agy_dirs tl
      | None -> (
          match args with
          | [] ->
              (match
                 Db.resolve_format ~allowed:[ "json"; "table" ]
                   ~stdout_is_tty:(Db.stdout_is_tty ()) fmt_opt
               with
               | Ok fmt ->
                   (List.rev pos, sid_opt, phase_opt, after_step_opt, limit, fmt,
                    List.rev dirs, List.rev pi_dirs, List.rev agy_dirs)
               | Error msg -> usage msg)
          | "--session" :: s :: tl ->
              if sid_opt <> None then usage "duplicate flag --session";
              parse pos (Some s) phase_opt after_step_opt limit fmt_opt dirs pi_dirs agy_dirs tl
          | [ "--session" ] -> usage "--session needs a value"
          | "--phase" :: p :: tl ->
              if phase_opt <> None then usage "duplicate flag --phase";
              if not (List.mem p valid_phases) then
                usage ("--phase must be one of init, red-ink, induct, fin, standalone: " ^ p);
              parse pos sid_opt (Some p) after_step_opt limit fmt_opt dirs pi_dirs agy_dirs tl
          | [ "--phase" ] -> usage "--phase needs a value"
          | "--after-step" :: n :: tl ->
              if after_step_opt <> None then usage "duplicate flag --after-step";
              (match int_of_string_opt n with
               | Some k when k >= 0 -> parse pos sid_opt phase_opt (Some k) limit fmt_opt dirs pi_dirs agy_dirs tl
               | _ -> usage ("--after-step must be a non-negative integer: " ^ n))
          | [ "--after-step" ] -> usage "--after-step needs a value"
          | "--limit" :: n :: tl ->
              (match int_of_string_opt n with
               | Some k when k >= 1 -> parse pos sid_opt phase_opt after_step_opt k fmt_opt dirs pi_dirs agy_dirs tl
               | _ -> usage ("--limit must be a positive integer: " ^ n))
          | [ "--limit" ] -> usage "--limit needs a value"
          | ("--dir" | "--claude-dir") :: d :: tl ->
              parse pos sid_opt phase_opt after_step_opt limit fmt_opt (d :: dirs) pi_dirs agy_dirs tl
          | "--pi-dir" :: d :: tl ->
              parse pos sid_opt phase_opt after_step_opt limit fmt_opt dirs (d :: pi_dirs) agy_dirs tl
          | "--agy-dir" :: d :: tl ->
              parse pos sid_opt phase_opt after_step_opt limit fmt_opt dirs pi_dirs (d :: agy_dirs) tl
          | [ ("--dir" | "--claude-dir" | "--pi-dir" | "--agy-dir") as f ] -> usage (f ^ " needs a value")
          | f :: _ when String.length f > 0 && f.[0] = '-' -> usage ("unknown warden human-log flag: " ^ f)
          | p :: tl -> parse (p :: pos) sid_opt phase_opt after_step_opt limit fmt_opt dirs pi_dirs agy_dirs tl) in
    let (pos, sid_opt, phase_opt, after_step, limit, fmt, dirs, pi_dirs, agy_dirs) =
      parse [] None None None 200 None [] [] [] rest in
    let quest_opt = match pos with
      | [] -> None
      | [ q ] -> Some q
      | _ -> usage "bp3 warden human-log takes at most one <quest-or-map>" in
    match quest_opt, sid_opt with
    | Some _, Some _ -> usage "pass either <quest-or-map> or --session <id|latest>, not both"
    | None, None -> usage "bp3 warden human-log requires <quest-or-map> or --session <id|latest>"
    | Some slug, None ->
        let target = resolve_warden_target_or_fail slug in
        let scope = match target with `Quest _ -> "quest" | `Map _ -> "map" in
        let (sessions, interactions, truncated, warnings) =
          Warden_io.load_human_log_target target ~phase:phase_opt ~after_step ~limit ~dirs ~pi_dirs ~agy_dirs in
        if fmt = "table" then
          print_string (Warden.human_log_to_table ~warnings ~scope ~target:slug ~interactions ~truncated ())
        else
          print_endline (Yojson.Safe.to_string
            (Warden.human_log_to_json ~warnings ~scope ~target:slug ~sessions ~interactions ~truncated ()));
        0
    | None, Some sid ->
        (match Warden_io.load_human_log_session sid ~phase:phase_opt ~after_step ~limit ~dirs ~pi_dirs ~agy_dirs with
         | None, warnings -> not_found_session sid warnings
         | Some (resolved_sid, sessions, interactions, truncated), warnings ->
             if fmt = "table" then
               print_string (Warden.human_log_to_table ~warnings ~scope:"session" ~target:resolved_sid ~interactions ~truncated ())
             else
               print_endline (Yojson.Safe.to_string
                 (Warden.human_log_to_json ~warnings ~scope:"session" ~target:resolved_sid ~sessions ~interactions ~truncated ()));
             0)

let do_warden_query rest =
  if List.exists is_help rest then (print_string help_warden; 0)
  else
    let rec parse pos around_opt window fmt_opt dirs pi_dirs agy_dirs args =
      match Db.split_opt_value "--format" args with
      | Some (Error msg) -> usage msg
      | Some (Ok (v, tl)) ->
          if fmt_opt <> None then usage "duplicate flag --format";
          parse pos around_opt window (Some v) dirs pi_dirs agy_dirs tl
      | None -> (
          match args with
          | [] ->
              (match
                 Db.resolve_format ~allowed:[ "json"; "table" ]
                   ~stdout_is_tty:(Db.stdout_is_tty ()) fmt_opt
               with
               | Ok fmt ->
                   (List.rev pos, around_opt, window, fmt,
                    List.rev dirs, List.rev pi_dirs, List.rev agy_dirs)
               | Error msg -> usage msg)
          | "--around" :: n :: tl ->
              (match int_of_string_opt n with
               | Some k when k >= 0 -> parse pos (Some k) window fmt_opt dirs pi_dirs agy_dirs tl
               | _ -> usage ("--around must be a non-negative integer: " ^ n))
          | [ "--around" ] -> usage "--around needs a value"
          | "--window" :: n :: tl ->
              (match int_of_string_opt n with
               | Some k when k >= 0 -> parse pos around_opt k fmt_opt dirs pi_dirs agy_dirs tl
               | _ -> usage ("--window must be a non-negative integer: " ^ n))
          | [ "--window" ] -> usage "--window needs a value"
          | ("--dir" | "--claude-dir") :: d :: tl ->
              parse pos around_opt window fmt_opt (d :: dirs) pi_dirs agy_dirs tl
          | "--pi-dir" :: d :: tl ->
              parse pos around_opt window fmt_opt dirs (d :: pi_dirs) agy_dirs tl
          | "--agy-dir" :: d :: tl ->
              parse pos around_opt window fmt_opt dirs pi_dirs (d :: agy_dirs) tl
          | [ ("--dir" | "--claude-dir" | "--pi-dir" | "--agy-dir") as f ] -> usage (f ^ " needs a value")
          | f :: _ when String.length f > 0 && f.[0] = '-' -> usage ("unknown warden query flag: " ^ f)
          | p :: tl -> parse (p :: pos) around_opt window fmt_opt dirs pi_dirs agy_dirs tl) in
    let (pos, around_opt, window, fmt, dirs, pi_dirs, agy_dirs) =
      parse [] None 5 None [] [] [] rest in
    let sid = match pos with
      | [ s ] -> s
      | [] -> usage "bp3 warden query requires <session-id|latest>"
      | _ -> usage "bp3 warden query takes exactly one <session-id|latest>" in
    let around = match around_opt with
      | Some a -> a
      | None -> usage "bp3 warden query requires --around <step>" in
    match Warden_io.load_query_session sid ~around ~window ~dirs ~pi_dirs ~agy_dirs with
    | None, warnings -> not_found_session sid warnings
    | Some (resolved_sid, harness, steps), warnings ->
        if fmt = "table" then
          print_string (Warden.query_to_table ~warnings ~session_id:resolved_sid ~harness ~around ~window ~steps ())
        else
          print_endline (Yojson.Safe.to_string
            (Warden.query_to_json ~warnings ~session_id:resolved_sid ~harness ~around ~window ~steps ()));
        0

let do_warden rest =
  match rest with
  | sub :: tl when sub = Names.verb_human_log -> do_warden_human_log tl
  | sub :: tl when sub = Names.verb_query -> do_warden_query tl
  | _ ->
  if List.exists is_help rest then (print_string help_warden; 0)
  else
    let rec parse pos sid_opt last_n all_flag no_sessions fmt_opt dirs pi_dirs agy_dirs args =
      match Db.split_opt_value "--format" args with
      | Some (Error msg) -> usage msg
      | Some (Ok (v, tl)) ->
          if fmt_opt <> None then usage "duplicate flag --format";
          parse pos sid_opt last_n all_flag no_sessions (Some v) dirs pi_dirs agy_dirs tl
      | None -> (
          match args with
          | [] ->
              (match
                 Db.resolve_format ~allowed:[ "json"; "table" ]
                   ~stdout_is_tty:(Db.stdout_is_tty ()) fmt_opt
               with
               | Ok fmt ->
                   (List.rev pos, sid_opt, last_n, all_flag, no_sessions, fmt,
                    List.rev dirs, List.rev pi_dirs, List.rev agy_dirs)
               | Error msg -> usage msg)
          | "--session" :: s :: tl ->
              if sid_opt <> None then usage "duplicate flag --session";
              parse pos (Some s) last_n all_flag no_sessions fmt_opt dirs pi_dirs agy_dirs tl
          | [ "--session" ] -> usage "--session needs a value"
          | "--all" :: tl -> parse pos sid_opt last_n true no_sessions fmt_opt dirs pi_dirs agy_dirs tl
          | "--no-sessions" :: tl -> parse pos sid_opt last_n all_flag true fmt_opt dirs pi_dirs agy_dirs tl
          | "--last" :: n :: tl ->
              (match int_of_string_opt n with
               | Some k when k >= 1 -> parse pos sid_opt (Some k) all_flag no_sessions fmt_opt dirs pi_dirs agy_dirs tl
               | _ -> usage ("--last must be a positive integer: " ^ n))
          | [ "--last" ] -> usage "--last needs a value"
          | ("--dir" | "--claude-dir") :: d :: tl ->
              parse pos sid_opt last_n all_flag no_sessions fmt_opt (d :: dirs) pi_dirs agy_dirs tl
          | "--pi-dir" :: d :: tl ->
              parse pos sid_opt last_n all_flag no_sessions fmt_opt dirs (d :: pi_dirs) agy_dirs tl
          | "--agy-dir" :: d :: tl ->
              parse pos sid_opt last_n all_flag no_sessions fmt_opt dirs pi_dirs (d :: agy_dirs) tl
          | [ ("--dir" | "--claude-dir" | "--pi-dir" | "--agy-dir") as f ] -> usage (f ^ " needs a value")
          | f :: _ when String.length f > 0 && f.[0] = '-' -> usage ("unknown warden flag: " ^ f)
          | p :: tl -> parse (p :: pos) sid_opt last_n all_flag no_sessions fmt_opt dirs pi_dirs agy_dirs tl) in
    let (pos, sid_opt, last_n, all_flag, no_sessions, fmt, dirs, pi_dirs, agy_dirs) =
      parse [] None None false false None [] [] [] rest in
    let quest_opt = match pos with
      | [] -> None
      | [ q ] -> Some q
      | _ -> usage "bp3 warden takes at most one <quest>" in
    if sid_opt <> None && (quest_opt <> None || all_flag || last_n <> None || no_sessions) then
      usage "--session cannot be combined with <quest>, --last, --all, or --no-sessions";
    if quest_opt <> None && (all_flag || last_n <> None) then
      usage "pass either <quest> or --last/--all, not both";
    if all_flag && last_n <> None then
      usage "pass either --last or --all, not both";
    match sid_opt with
    | Some sid ->
        (match Warden_io.load_session_evidence sid ~dirs ~pi_dirs ~agy_dirs with
         | None, warnings -> not_found_session sid warnings
         | Some (_resolved_sid, ev), _warnings ->
             let findings = Warden.run ev in
             if fmt = "table" then print_string (Warden.to_table ev findings)
             else print_endline (Yojson.Safe.to_string (Warden.to_json ev findings));
             0)
    | None ->
        let (scope, targets) = match quest_opt with
          | Some slug ->
              let target = resolve_warden_target_or_fail slug in
              let scope = match target with `Quest _ -> "quest" | `Map _ -> "map" in
              (scope, [ target ])
          | None ->
              let last = Option.value last_n ~default:5 in
              let qs = Warden_io.select_real_quests ~last ~all:all_flag in
              ("repo", List.map (fun q -> `Quest q) qs) in
        let ev = Warden_io.load ~scope ~targets ~no_sessions ~dirs ~pi_dirs ~agy_dirs in
        let findings = Warden.run ev in
        if fmt = "table" then print_string (Warden.to_table ev findings)
        else print_endline (Yojson.Safe.to_string (Warden.to_json ev findings));
        0

let help_config = "bp3 config - read-only view of machine-local bp3 config (<git-common-dir>/bp3/, never committed):\n\
  bp3 config [--source] [--format json|table]   mode, thresholds, and desks (read-only; never writes .git/bp3/)\n\
  Outside a git repo there is no config store and the call refuses E_NOT_FOUND.\n\
Example: bp3 config --format table\n"

(* Node 5 guard: an older-MAJOR binary never writes in a newer repo.
   Newer MINOR/PATCH only warns (warnings_of carries W_VERSION_AHEAD).
   guard.1: it runs at the write itself (Gitx.write_guard, set at entry),
   so no command shape can skip it; a call that writes nothing never
   reaches it. *)
let refuse_major_ahead () =
  match version_ahead () with
  | Some v when version_major v > version_major bp3_version ->
      err Names.e_version_ahead
        (`Assoc [("binary", json_str bp3_version); ("repo", json_str v)])
        "Repo was stamped by a newer MAJOR bp3; upgrade bp3 before writing." 1
  | _ -> ()

let repo_config_warnings () =
  match Backpack.load_opt (current_root ()) with
  | Ok (Some _) -> []
  | Ok None -> [ ("warnings", `List [ Backpack.warning_no_repo_config () ]) ]
  | Error detail ->
      err Names.e_invalid_config
        (`Assoc [("file", json_str Layout.manifest_file); ("detail", json_str detail)])
        ("Invalid " ^ Layout.manifest_file ^ ": " ^ detail) 1

let usage_text =
  "usage: bp3 [-C <dir>]... <cmd> | bp3 init [--harness=<pi|claude|codex|muse|agy|all>] | bp3 init-repo --lifecycle <alpha|beta|prod> [--lifecycle-note <text>] [--domain <llm-tool|web-automation|rich-web-ui>]... | bp3 skills install [--global] [--harness=...] | bp3 skills check [--frontmatter <dir>...] | bp3 skills prune-local | bp3 q ... | bp3 code list|show [...] | bp3 map list|ls|r|read|diagram|check|wave [<slug>] [--branch <ref>] [--format ...] | bp3 red-ink start|tick|advance|back|resume|status|finish [...] | bp3 pass list|render [...] | bp3 tool list|teach|install|check [...] | bp3 registry list|find|status|up|rollback|history [...] | bp3 taste list|status|review|compare [...] | bp3 log [--last <N>d|<N>h|--from <ts> [--to <ts>]] [--repo <name>]... [--kind <k>]... [--milestones] [--branches all|default] [--mine] [--author <id>]... [--limit N] [--format json|table] | bp3 warden [human-log|query|<quest>|--session <id|latest>] [--last N|--all] [--no-sessions] [--format json|table] | bp3 release (<quest> | --commit <sha>) [...] | bp3 db info|backup|check|config [...] | bp3 repo add|list|remove [...] | bp3 ticket add|list|read|claim|unclaim|done|dismiss [...] | bp3 harness statusline [--format ansi|json] [--cwd <dir>] [--no-color] | bp3 harness desk derive|create|inspect|remove|prepare|check|exit|release|list|prune ... | bp3 worktree ... (alias of harness desk) | bp3 config [--source] [--format json|table]"

let drain_stdin_if_piped () =
  if not (try Unix.isatty Unix.stdin with Unix.Unix_error _ -> false) then
    (try ignore (In_channel.input_all stdin) with Sys_error _ | End_of_file -> ())

let do_skills = function
  | "install" :: rest -> Skills_io.run_install rest
  | "check" :: rest -> Skills_io.run_check rest
  | "prune-local" :: rest -> Skills_io.run_prune_local rest
  | _ ->
      prerr_endline usage_text;
      2

let help_q_check = "bp3 q check - validate a Quest Book (static unless --probe):\n\
  bp3 q check <quest> [--file <path>] [--probe | --chapter shape|scope|contract|design|decisions|red_chair|nodes] [--format json|table]\n\
  --probe checks declared prerequisites after validation (trusted books and tools only, 5s per CLI).\n\
  --file validates an explicit quest JSON file (e.g. quest.red-ink.json) instead of docs/quests/<quest>/quest.json.\n\
  --chapter filters quest.json#chapters.<id> (every check maps 1:1 to a chapter key).\n\
  Exits 0 when 0 critical/major findings exist (minor findings are advisory); exits 1 on blocking findings.\n\
Example: bp3 q check my-quest --file docs/quests/my-quest/quest.red-ink.json --format json\n"

type q_check_opts = {
  qc_file : string option;
  qc_chapter : Chapter.chapter_id option;
  qc_fmt : string;
  qc_probe : bool;
}

let parse_q_check_flags ?(stdout_is_tty = Db.stdout_is_tty ()) args : (q_check_opts, cli_err) result =
  let parse_chapter v =
    match Chapter.chapter_id_of_string v with
    | Some cid -> Ok cid
    | None ->
        cli_usage ("unknown --chapter: " ^ v
                   ^ " (expected shape|scope|contract|design|decisions|red_chair|nodes)") in
  let rec loop probe file_opt ch_opt fmt_opt args =
    match Db.split_opt_value "--format" args with
    | Some (Error msg) -> cli_usage msg
    | Some (Ok (v, rest)) ->
        if fmt_opt <> None then cli_usage "duplicate flag --format"
        else loop probe file_opt ch_opt (Some v) rest
    | None -> (
        match args with
        | "--probe" :: rest ->
            if probe then cli_usage "duplicate flag --probe"
            else loop true file_opt ch_opt fmt_opt rest
        | [] when probe && ch_opt <> None -> cli_usage "--probe requires a full check without --chapter"
        | [] ->
            (match Db.resolve_format ~allowed:[ "json"; "table" ] ~stdout_is_tty fmt_opt with
             | Ok fmt -> Ok { qc_file = file_opt; qc_chapter = ch_opt; qc_fmt = fmt; qc_probe = probe }
             | Error msg -> cli_usage msg)
        | "--file" :: v :: rest ->
            if file_opt <> None then cli_usage "duplicate flag --file"
            else loop probe (Some v) ch_opt fmt_opt rest
        | "--chapter" :: v :: rest ->
            if ch_opt <> None then cli_usage "duplicate flag --chapter"
            else
              (match parse_chapter v with
               | Ok cid -> loop probe file_opt (Some cid) fmt_opt rest
               | Error _ as e -> e)
        | [ ("--file" | "--chapter") as f ] ->
            cli_usage (f ^ " needs a value")
        | s :: rest when String.starts_with ~prefix:"--file=" s ->
            let v = String.sub s 7 (String.length s - 7) in
            if file_opt <> None then cli_usage "duplicate flag --file"
            else loop probe (Some v) ch_opt fmt_opt rest
        | s :: rest when String.starts_with ~prefix:"--chapter=" s ->
            let v = String.sub s 10 (String.length s - 10) in
            if ch_opt <> None then cli_usage "duplicate flag --chapter"
            else
              (match parse_chapter v with
               | Ok cid -> loop probe file_opt (Some cid) fmt_opt rest
               | Error _ as e -> e)
        | f :: _ when String.length f > 0 && f.[0] = '-' ->
            cli_usage ("unknown flag in bp3 q check: " ^ f)
        | stray :: _ ->
            cli_usage ("stray positional in bp3 q check: " ^ stray)) in
  loop false None None None args

let do_q_check argv =
  match argv with
  | [] -> usage "bp3 q check needs a quest slug"
  | h :: _ when is_help h -> print_string help_q_check; 0
  | quest :: tail ->
      if List.exists is_help tail then (print_string help_q_check; 0)
      else begin
        check_slug quest;
        let open Syntax.Result_syntax in
        let (opts, res) =
          unwrap_cli_result
            (let* opts = parse_q_check_flags tail in
             let* res =
               Red_ink_io.validate_quest_file
                 ~root:(current_root ())
                 ~quest
                 ~file_opt:opts.qc_file
                 ~chapter_opt:opts.qc_chapter in
             Ok (opts, res)) in
        let findings =
          if opts.qc_probe && not (Chapter.has_blocking res.cfr_findings) then
            res.cfr_findings @ Prerequisite_io.check ~path:(Db.getenv_opt "PATH") res.cfr_prerequisites
          else res.cfr_findings in
        if opts.qc_fmt = "table" then
          print_string
            (Chapter.render_table
               ~file:res.cfr_file ~digest:res.cfr_digest
               ~quest ~chapter_opt:opts.qc_chapter ~lifecycle:res.cfr_lifecycle
               findings)
        else
          print_endline
            (Yojson.Safe.to_string
               (Chapter.render_json
                  ~file:res.cfr_file ~digest:res.cfr_digest
                  ~quest ~chapter_opt:opts.qc_chapter ~lifecycle:res.cfr_lifecycle
                  findings));
        if Chapter.has_blocking findings then 1 else 0
      end

let run_q argv =
  let id = identity () in
  match argv with
  | [_;"n";_;"e";"grade";h] | [_;("u"|"update");_;"grade";h] when is_help h ->
      print_string help_update; 0
  | "-h" :: _ | "--help" :: _ -> print_string help_q; 0
  | "--version" :: _ -> print_endline bp3_version; 0
  | "hooks" :: _ ->
      (* fail-open emitter: Hooks.handle never raises, always exit 0 *)
      print_endline (Yojson.Safe.to_string (Hooks.handle ())); 0
  | "check" :: rest -> Gitx.resolve_git_root (); do_q_check rest
  | "icebox" :: (h :: _) when is_help h -> print_string help_icebox; 0
  | "icebox" :: ("r" | "read") :: (h :: _) when is_help h -> print_string help_icebox; 0
  | "icebox" :: rest -> Gitx.resolve_git_root (); do_icebox rest
  | "approve" :: tail when List.exists is_help tail -> print_string help_approve; 0
  | first :: (h :: _) when is_verb first && is_help h -> print_string help_quest_door; 0
  | _quest :: (h :: _) when is_help h -> print_string help_node_door; 0
  | _quest :: verb_raw :: (h :: _) when is_verb verb_raw && is_help h ->
      print_string (if normalize_verb verb_raw = "u" then help_update else help_node_door); 0
  | q :: "approve" :: (h :: _) when not (is_verb q) && is_help h -> print_string help_approve; 0
  | q :: "approve" :: _ :: tail when not (is_verb q) && List.exists is_help tail -> print_string help_approve; 0
  | [] -> usage "no command"
  | _ ->
      Gitx.resolve_git_root ();
      match argv with
      | "approve" :: tail ->
          let (pos, fl) = split_flags tail in
          let (q_opt, n_opt) =
            match pos with
            | [] -> (None, None)
            | [q] -> (Some q, None)
            | [q; n] -> (Some q, Some n)
            | _ -> usage "approve takes at most <quest> <node>" in
          let (quest, node) = unwrap_cli_result (resolve_pending_approval ~quest:q_opt ~node:n_opt) in
          if fl.show then begin
            let fmt = resolve_q_fmt ~default_tty:"table" ~default_pipe:"json" ~allowed:[ "json"; "table" ] fl in
            let v = do_approve_show quest node in
            print_verdict ~fmt ~skip_version_check:fl.fast v; 0
          end else begin
            let fmt = resolve_q_fmt fl in
            let v = do_update quest node Names.edge_approve fl id in
            print_verdict ~fmt v; 0
          end
      | first :: rest when is_verb first ->
          let verb = normalize_verb first in
          (match verb, rest with
           | "c", tail ->
               let (pos, fl) = split_flags tail in
               let fmt = resolve_q_fmt fl in
               with_membership ~root:(current_root ()) (fun () -> match fl.file, pos with
                | Some fpath, [] ->
                    let v = do_quest_create_from_file None fpath fl id in print_verdict ~fmt v; 0
                | Some fpath, [quest] ->
                    let v = do_quest_create_from_file (Some quest) fpath fl id in print_verdict ~fmt v; 0
                | Some _, _ -> usage "stray positional in quest create"
                | None, [quest] ->
                    let v = do_quest_create quest fl id in print_verdict ~fmt v; 0
                | None, [] -> usage "quest create needs a quest name"
                | None, _ -> usage "stray positional in quest create")
       | "r", rest ->
           let (pos, fl) = split_flags rest in
           reject_approve_flags fl;
           (match pos with
            | [] ->
                let fmt =
                  resolve_q_fmt ~default_tty:"table" ~default_pipe:"json"
                    ~allowed:[ "json"; "table"; "tree"; "list" ] fl in
                if fmt = "list" then (
                  print_string (Db.format_list (list_quests ())); 0
                ) else (
                  let qs = List.map (fun q ->
                    let (view, _, _, _) = quest_view ~include_changes:(not fl.fast) q in view) (list_quests ()) in
                  print_verdict ~fmt ~skip_version_check:fl.fast
                    (`Assoc ([("ok", `Bool true); ("quests", `List qs)] @ repo_config_warnings ())); 0
                )
            | [q] ->
                let fmt =
                  resolve_q_fmt ~default_tty:"table" ~default_pipe:"json"
                    ~allowed:[ "json"; "table"; "tree" ] fl in
                let (view, _, _, _) = quest_view ~include_changes:(not fl.fast) ~scoped_nodes:fl.fast q in
                print_verdict ~fmt ~skip_version_check:fl.fast
                  (`Assoc (("ok", `Bool true) ::
                    (match view with `Assoc fs -> fs | _ -> []) @ repo_config_warnings ())); 0
            | _ -> usage "quest read takes at most one quest")
       | "d", quest :: tail ->
           let (pos, fl) = split_flags tail in
           if pos <> [] then usage "stray positional in quest delete";
           let fmt = resolve_q_fmt fl in
           let v = do_quest_delete quest fl id in print_verdict ~fmt v; 0
       | "d", [] -> usage "quest delete needs a quest name"
       | _ -> usage "quest door verbs are c, r, d")
  | _q :: "diagram" :: (h :: _) when is_help h -> print_string help_diagram; 0
  | quest :: "diagram" :: tail -> do_diagram quest tail
  | _q :: "metrics" :: (h :: _) when is_help h -> print_string help_metrics; 0
  | _q :: "metrics" :: _ :: (h :: _) when is_help h -> print_string help_metrics; 0
  | quest :: "metrics" :: tail -> do_metrics quest tail
  | _q :: "scratchpad" :: (h :: _) when is_help h -> print_string help_scratchpad; 0
  | _q :: "scratchpad" :: _ :: (h :: _) when is_help h -> print_string help_scratchpad; 0
  | quest :: "scratchpad" :: tail -> do_scratchpad quest tail id
  | _q :: "dep" :: (h :: _) when is_help h -> print_string help_dep; 0
  | quest :: "dep" :: node :: tail ->
      let (pos, fl) = split_flags tail in
      if pos <> [] then usage "stray positional in dep";
      let fmt = resolve_q_fmt fl in
      let v = do_node_dep quest node fl id in print_verdict ~fmt v; 0
  | _quest :: "approve" :: [] -> usage "approve needs <node> --reason <why>"
  | _quest :: "approve" :: node :: _ when String.starts_with ~prefix:"-" node ->
      usage "approve needs <node> --reason <why>"
  | quest :: "approve" :: node :: tail ->
      let (pos, fl) = split_flags tail in
      if pos <> [] then usage "stray positional in approve";
      if fl.show then begin
        let fmt = resolve_q_fmt ~default_tty:"table" ~default_pipe:"json" ~allowed:[ "json"; "table" ] fl in
        let v = do_approve_show quest node in
        print_verdict ~fmt ~skip_version_check:fl.fast v; 0
      end else begin
        let fmt = resolve_q_fmt fl in
        let v = do_update quest node Names.edge_approve fl id in
        print_verdict ~fmt v; 0
      end
  | _g :: "n" :: (h :: _) when is_help h -> print_string help_node_door; 0
  | quest :: "n" :: ("c" | "create") :: node :: tail ->
      let (pos, fl) = split_flags tail in
      if pos <> [] then usage "stray positional in node create";
      let fmt = resolve_q_fmt fl in
      let v = do_node_create quest node fl id in print_verdict ~fmt v; 0
  | quest :: "n" :: node :: ("r" | "read") :: tail ->
      let (pos, fl) = split_flags tail in
      if pos <> [] then usage "stray positional in node read";
      reject_approve_flags fl;
      let fmt =
        resolve_q_fmt ~default_tty:"table" ~default_pipe:"json"
          ~allowed:[ "json"; "table"; "tree" ] fl in
      (match fold_quest quest with None -> not_found "quest" quest | Some _ -> ());
      print_verdict ~fmt ~skip_version_check:fl.fast
        (node_verdict ~include_changes:(not fl.fast) ~events:(Review.events quest node) quest node); 0
  | _ :: "n" :: _ :: "prepare-grades" :: [h] when is_help h ->
      print_endline "Prepare or replace a handed-off review. Example: bp3 q demo n node-a prepare-grades --attempt 2"; 0
  | quest :: "n" :: node :: "prepare-grades" :: tail ->
      check_slug quest; check_slug node;
      let attempt = match tail with
        | ["--attempt"; raw] -> (match int_of_string_opt raw with
            | Some n when n > 0 -> n | _ -> usage "positive attempt required")
        | _ -> usage "prepare-grades --attempt N" in
      let prep = Review.run ~quest ~node ~attempt ~id ~expect_seq:None in
      print_verdict ~fmt:"json" (`Assoc ["ok",`Bool true;"grade_prep",prep]); 0
  | quest :: "n" :: node :: v :: tail when v = Names.verb_brief ->
      print_verdict ~fmt:"json" (do_brief quest node tail); 0
  | quest :: "n" :: node :: "e" :: edge :: tail ->
      let (pos, fl) = edge_flags edge tail in
      if pos <> [] then usage "stray positional in nested edge";
      let fmt = resolve_q_fmt fl in
      let v = do_update quest node edge fl id in
      print_verdict ~fmt v; 0
  | quest :: "n" :: node :: [] ->
      let fmt = if Db.stdout_is_tty () then "table" else "json" in
      (match fold_quest quest with None -> not_found "quest" quest | Some _ -> ());
      print_verdict ~fmt (node_verdict ~include_changes:true ~events:(Review.events quest node) quest node); 0
  | quest :: verb_raw :: rest when is_verb verb_raw ->
      let verb = normalize_verb verb_raw in
      (match verb, rest with
       | "c", node :: tail ->
           let (pos, fl) = split_flags tail in
           if pos <> [] then usage "stray positional in node create";
           let fmt = resolve_q_fmt fl in
           let v = do_node_create quest node fl id in print_verdict ~fmt v; 0
       | "c", [] -> usage "node create needs an node name"
       | "r", rest ->
           let (pos, fl) = split_flags rest in
           reject_approve_flags fl;
           let fmt =
             resolve_q_fmt ~default_tty:"table" ~default_pipe:"json"
               ~allowed:[ "json"; "table"; "tree" ] fl in
           (match pos with
            | [] ->
                let (view, _, _, _) = quest_view ~include_changes:(not fl.fast) ~scoped_nodes:fl.fast quest in
                print_verdict ~fmt ~skip_version_check:fl.fast
                  (`Assoc (("ok", `Bool true) ::
                    (match view with `Assoc fs -> fs | _ -> []) @ repo_config_warnings ())); 0
            | [e] ->
                (match fold_quest quest with None -> not_found "quest" quest | Some _ -> ());
                print_verdict ~fmt ~skip_version_check:fl.fast
                  (node_verdict ~include_changes:(not fl.fast) ~events:(Review.events quest e) quest e); 0
            | _ -> usage "node read takes at most one node")
       | "u", node :: edge :: tail ->
           let (pos, fl) = edge_flags edge tail in
           if pos <> [] then usage "stray positional in update";
           let fmt = resolve_q_fmt fl in
           let v = do_update quest node edge fl id in
           print_verdict ~fmt v; 0
       | "u", _ -> usage "update needs <node> <edge>"
       | "d", node :: tail ->
           let (pos, fl) = split_flags tail in
           if pos <> [] then usage "stray positional in node delete";
           let fmt = resolve_q_fmt fl in
           let v = do_node_delete quest node fl id in print_verdict ~fmt v; 0
       | "d", [] -> usage "node delete needs an node name"
       | _ -> usage "node door verbs are c, r, u, d")
  | _ -> usage "expected: bp3 q c|r|d ... or bp3 q <quest> c|r|u|d ... (see bp3 q -h)"

let help_init_repo =
  "bp3 init-repo - scaffold backpack.json & plans/ and register repo:\n\
   \  bp3 init-repo --lifecycle <alpha|beta|prod> [--lifecycle-note <text>] [--domain <llm-tool|web-automation|rich-web-ui>]...\n\
   Explicit --lifecycle is required when creating backpack.json (zero silent defaults).\n\
   Repeatable --domain sets repo domain(s) and seeds a valid default context.json when absent.\n\
   Re-running in a repo with a valid backpack.json is idempotent and preserves it byte-for-byte\n\
   (refusing E_EXISTS if --domain conflicts with an existing backpack.json).\n"

let parse_init_repo_flags args =
  let rec go lc note doms = function
    | [] -> (lc, note, Backpack.canonicalize_domains doms)
    | "--lifecycle" :: v :: rest ->
        if lc <> None then usage "duplicate flag --lifecycle";
        (match Backpack.lifecycle_of_string v with
         | Some parsed -> go (Some parsed) note doms rest
         | None -> usage ("invalid --lifecycle: " ^ v ^ " (expected alpha|beta|prod)"))
    | "--lifecycle" :: [] -> usage "--lifecycle requires alpha|beta|prod"
    | "--lifecycle-note" :: v :: rest ->
        if note <> None then usage "duplicate flag --lifecycle-note";
        if String.trim v = "" then usage "--lifecycle-note must be non-empty";
        go lc (Some v) doms rest
    | "--lifecycle-note" :: [] -> usage "--lifecycle-note requires a value"
    | "--domain" :: v :: rest ->
        (match Backpack.domain_of_string v with
         | Some parsed ->
             if List.mem parsed doms then usage ("duplicate --domain: " ^ v);
             go lc note (parsed :: doms) rest
         | None ->
             usage
               (Printf.sprintf "invalid --domain: %s (expected %s)"
                  v (String.concat "|" Backpack.valid_domains)))
    | "--domain" :: [] ->
        usage ("--domain requires " ^ String.concat "|" Backpack.valid_domains)
    | a :: _ -> usage ("unknown argument for init-repo: " ^ a) in
  go None None [] args

let do_init_repo args =
  match args with
  | h :: _ when is_help h -> print_string help_init_repo; 0
  | _ ->
      let (flag_lc, flag_note, flag_domains) = parse_init_repo_flags args in
      Gitx.resolve_git_root ();
      let r = current_root () in
      let manifest_path = Filename.concat r Layout.manifest_file in
      let manifest_exists = Sys.file_exists manifest_path in
      let existing_cfg =
        if manifest_exists then
          match Backpack.load_opt r with
          | Ok (Some cfg) -> Some cfg
          | Ok None -> None
          | Error detail ->
              err Names.e_invalid_config
                (`Assoc [("file", json_str Layout.manifest_file); ("detail", json_str detail)])
                ("Existing " ^ Layout.manifest_file ^ " is invalid: " ^ detail) 1
        else None in
      let domains_to_json ds =
        `List (List.map (fun d -> json_str (Backpack.domain_to_string d)) ds) in
      (match existing_cfg, flag_domains with
       | Some cfg, req_doms when req_doms <> [] && cfg.Backpack.domains <> req_doms ->
           err Names.e_exists
             (`Assoc [
                ("file", json_str Layout.manifest_file);
                ("existing_domains", domains_to_json cfg.Backpack.domains);
                ("requested_domains", domains_to_json req_doms);
              ])
             ("Existing " ^ Layout.manifest_file ^ " declares different domains; refusing to overwrite.") 1
       | _ -> ());
      let lc_for_create =
        if manifest_exists then None
        else
          match flag_lc with
          | Some lc -> Some lc
          | None ->
              usage ("--lifecycle alpha|beta|prod is required when creating " ^ Layout.manifest_file) in
      let plans = [("plans/default.yaml", "goal_type: default\nmax_cycles: 10\ngrade:\n  required: true\nland: auto\n");
                   ("plans/direct.yaml", "goal_type: direct\nmax_cycles: 0\ngrade:\n  required: false\nland: auto\n")] in
      (try Unix.mkdir (Filename.concat r "plans") 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
      List.iter (fun (rel, content) ->
        let path = Filename.concat r rel in
        if Sys.file_exists path then begin
          let existing = let ic = open_in_bin path in
            let s = really_input_string ic (in_channel_length ic) in close_in ic; s in
          if existing <> content then
            err Names.e_exists (`Assoc [("plan", json_str rel)])
              "Plan already exists with different content; refusing to overwrite." 1
        end else begin
          let oc = open_out_bin path in output_string oc content; close_out oc
        end) plans;
      let (manifest_created, effective_lc, effective_domains, effective_repo) =
        match existing_cfg with
        | Some cfg ->
            (false, Some cfg.Backpack.lifecycle, cfg.Backpack.domains, cfg.Backpack.repo)
        | None ->
            let lc = Option.get lc_for_create in
            let repo_slug = Layout.sanitize_repo_slug (Filename.basename (Worktree.main_root ())) in
            let target_br =
              if ref_tip "refs/heads/master" <> None then "master"
              else if ref_tip "refs/heads/main" <> None then "main"
              else "master" in
            let oc = open_out_bin manifest_path in
            Fun.protect ~finally:(fun () -> close_out oc)
              (fun () ->
                 output_string oc
                   (Backpack.render_default ~repo:repo_slug ~target:target_br
                      ~lifecycle:lc ?lifecycle_note:flag_note ~domains:flag_domains ()));
            (true, Some lc, flag_domains, repo_slug) in
      let context_created =
        match Context_spec.default_for_domains ~repo:effective_repo
                ~today:(Config.today_ymd ()) effective_domains with
        | Some doc ->
            let ctx_path = Filename.concat r Layout.repo_context_file in
            if Sys.file_exists ctx_path then false
            else begin
              let rendered = Yojson.Safe.pretty_to_string (Context_spec.to_json doc) ^ "\n" in
              let oc = open_out_bin ctx_path in
              Fun.protect ~finally:(fun () -> close_out oc)
                (fun () -> output_string oc rendered);
              true
            end
        | None -> false in
      if Git_discover.is_git_dir r then
        (try ignore (Repo_store.auto_register ~path:r ())
         with Db.Error (code, json) -> raise (Verdict (code, json)));
      let lc_json = match effective_lc with
        | Some lc -> json_str (Backpack.lifecycle_to_string lc)
        | None -> `Null in
      print_verdict ~fmt:"json" (`Assoc [("ok", `Bool true);
        ("manifest", json_str Layout.manifest_file);
        ("manifest_created", `Bool manifest_created);
        ("lifecycle", lc_json);
        ("domains", domains_to_json effective_domains);
        ("context_created", `Bool context_created);
        ("plans", `List (List.map (fun (p, _) -> json_str p) plans))]); 0

let run argv =
  let id = identity () in
  match argv with
  | "-h" :: _ | "--help" :: _ ->
      print_endline usage_text;
      print_endline "  bp3 q -h for quest/node doors"; 0
  | "--version" :: _ -> print_endline bp3_version; 0
  | "g" :: "hooks" :: _ ->
      drain_stdin_if_piped ();
      prerr_endline "bp3 g was renamed to bp3 q; re-run bp3 skills install"; 0
  | "g" :: _ ->
      prerr_endline "bp3 g was renamed to bp3 q"; 2
  | "q" :: rest -> run_q rest
  | door :: rest when door = Names.door_code -> Code_lookup_io.run ~cwd:(Sys.getcwd ()) rest
  | "map" :: rest -> Gitx.resolve_git_root (); Quest_map_io.run rest
  | "red-ink" :: rest -> Gitx.resolve_git_root (); Red_ink_io.run rest
  | "pass" :: rest -> Gitx.resolve_git_root (); Pass_io.run rest
  | "n" :: _ -> usage "bp3 n is retired; use bp3 q <quest> n <node> r"
  | "e" :: _ -> usage "bp3 e is retired; use bp3 q <quest> n <node> e <edge>"
  | "init" :: rest -> Skills_io.run_install rest
  | "skills" :: rest -> do_skills rest
  | "db" :: rest -> Db_cli.run rest
  | "repo" :: rest -> Repo_cli.run rest
  | "ticket" :: rest -> Ticket_cli.run rest
  | "tool" :: rest -> Tool_cli.run rest
  | "registry" :: rest -> Registry_cli.run rest
  | "log" :: rest -> Log_cli.run rest
  | door :: rest when door = Names.door_taste -> Taste_router.run rest
  | "harness" :: "statusline" :: rest -> Statusline_io.run rest
  | "harness" :: rest -> Gitx.resolve_git_root (); do_harness rest
  | "config" :: (h :: _) when is_help h -> print_string help_config; 0
  | "config" :: rest ->
      Gitx.resolve_git_root ();
      let (source, fmt) = parse_config_flags rest in
      print_verdict ~fmt (Config.view ~source); 0
  | "warden" :: rest -> Gitx.resolve_git_root (); do_warden rest
  | "release" :: rest ->
      Gitx.resolve_git_root ();
      let on_release_deploy ~install_root ~tag ~commit ~decider =
        let open Syntax.Result_syntax in
        let+ s = Registry_io.run_on_release ~install_root ~tag ~commit ~decider () in
        {
          Release_io.pd_status = s.rds_status;
          pd_deployments = s.rds_deployments;
          pd_retry_commands = s.rds_retry_commands;
          pd_detail = s.rds_detail;
        } in
      Release_io.run ~fence:Map_store.with_promotion_lock
        ~guard:(Map_release_io.guard_alternate ~except:None)
        ~on_map:(Map_release_io.run ~on_release_deploy)
        ~on_release_deploy rest id
  | "worktree" :: (h :: _) when is_help h -> print_string help_worktree; 0
  | "worktree" :: rest ->
      Gitx.resolve_git_root ();
      run_worktree_cmd rest
  | "init-repo" :: rest -> do_init_repo rest
  | _ ->
      prerr_endline usage_text; 2

let dispatch = run

let parse_leading_cwd_flags argv =
  let rec loop acc = function
    | "-C" :: dir :: rest ->
        if dir = "" then Gitx.cli_usage "-C requires a non-empty directory"
        else loop (dir :: acc) rest
    | [ "-C" ] -> Gitx.cli_usage "-C requires a directory"
    | tok :: rest when String.length tok >= 3 && String.sub tok 0 3 = "-C=" ->
        let dir = String.sub tok 3 (String.length tok - 3) in
        if dir = "" then Gitx.cli_usage "-C= requires a non-empty directory"
        else loop (dir :: acc) rest
    | rest -> Ok (List.rev acc, rest)
  in
  loop [] argv

let chdir_all dirs =
  Gitx.result_iter
    (fun dir ->
      try
        Unix.chdir dir;
        Ok ()
      with
      | Unix.Unix_error
          ((Unix.ENOENT | Unix.ENOTDIR | Unix.EACCES | Unix.ELOOP | Unix.ENAMETOOLONG), _, _) ->
          Gitx.cli_not_found "dir" dir
      | Unix.Unix_error (code, fn, arg) ->
          Gitx.cli_error "E_IO"
            (`Assoc
              [
                ("dir", Gitx.json_str dir);
                ("errno", Gitx.json_str (Unix.error_message code));
                ("syscall", Gitx.json_str fn);
                ("arg", Gitx.json_str arg);
              ])
            ("cannot change directory to " ^ dir ^ ": " ^ Unix.error_message code)
            1)
    dirs

let with_global_cwd dirs f =
  match dirs with
  | [] -> f ()
  | _ ->
      let orig_cwd_opt = try Some (Sys.getcwd ()) with Sys_error _ -> None in
      let orig_root = Gitx.current_root () in
      Fun.protect
        ~finally:(fun () ->
          (match orig_cwd_opt with
           | Some d -> (try Unix.chdir d with Unix.Unix_error _ -> ())
           | None -> ());
          Gitx.set_root orig_root)
        (fun () ->
          Db.with_env [ ("BP3_ROOT", None) ] (fun () ->
              Gitx.unwrap_cli_result (chdir_all dirs);
              Gitx.set_root (Sys.getcwd ());
              f ()))

let main argv =
  Gitx.write_guard := refuse_major_ahead;
  try
    let dirs, rest = Gitx.unwrap_cli_result (parse_leading_cwd_flags argv) in
    with_global_cwd dirs (fun () -> dispatch rest)
  with Verdict (code, v) ->
    print_endline (Yojson.Safe.to_string (stamp_run_id v));
    code

(* ---------- Zero-fork in-process CLI capture harness ---------- *)

type cli_result = {
  exit_code : int;
  stdout : string;
  stderr : string;
}

let capture_seq = ref 0

let open_capture_file prefix =
  incr capture_seq;
  let path =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "bp3-cli-%s-%d-%d.tmp" prefix (Unix.getpid ()) !capture_seq)
  in
  let fd = Unix.openfile path [ Unix.O_RDWR; Unix.O_CREAT; Unix.O_TRUNC ] 0o600 in
  (path, fd)

let read_fd_all fd =
  ignore (Unix.lseek fd 0 Unix.SEEK_SET);
  let buf = Buffer.create 256 in
  let chunk = Bytes.create 8192 in
  let rec loop () =
    match Unix.read fd chunk 0 8192 with
    | 0 -> Buffer.contents buf
    | n ->
        Buffer.add_subbytes buf chunk 0 n;
        loop ()
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> loop ()
  in
  loop ()

let write_fd_all fd s =
  let len = String.length s in
  let rec loop off =
    if off < len then
      match Unix.write_substring fd s off (len - off) with
      | n -> loop (off + n)
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> loop off
  in
  loop 0;
  ignore (Unix.lseek fd 0 Unix.SEEK_SET)

let safe_close fd =
  try Unix.close fd with Unix.Unix_error _ -> ()

let safe_unlink path =
  try Unix.unlink path with Unix.Unix_error _ -> ()

(* Force OCaml's Stdlib.stdin in_channel buffer (64KB) to invalidate before seeking to 0,
   since seek_in 0 within [0, max) satisfies in-memory without discarding stale bytes. *)
let reset_stdin_channel () =
  try
    let p = pos_in Stdlib.stdin in
    seek_in Stdlib.stdin (p + 131072);
    seek_in Stdlib.stdin 0
  with Sys_error _ -> ()

let run_captured_fn ?cwd ?(env = []) ?stdin f =
  let orig_cwd = Sys.getcwd () in
  let orig_root = Gitx.current_root () in
  let orig_guard = !Gitx.write_guard in
  let overrides =
    let base = List.map (fun (k, v) -> (k, if v = "" then None else Some v)) env in
    if List.mem_assoc "BP3_DECIDER" base then base else ("BP3_DECIDER", None) :: base
  in
  let out_ref = ref None in
  let err_ref = ref None in
  let in_ref = ref None in
  let orig_stdout = ref None in
  let orig_stderr = ref None in
  let orig_stdin = ref None in
  let cleanup () =
    (try flush stdout with Sys_error _ -> ());
    (try flush stderr with Sys_error _ -> ());
    (match !in_ref with Some _ -> reset_stdin_channel () | None -> ());
    (match !orig_stdout with
     | Some fd ->
         (try Unix.dup2 fd Unix.stdout with Unix.Unix_error _ -> ());
         safe_close fd
     | None -> ());
    (match !orig_stderr with
     | Some fd ->
         (try Unix.dup2 fd Unix.stderr with Unix.Unix_error _ -> ());
         safe_close fd
     | None -> ());
    (match !orig_stdin with
     | Some fd ->
         (try Unix.dup2 fd Unix.stdin with Unix.Unix_error _ -> ());
         safe_close fd
     | None -> ());
    (try Unix.chdir orig_cwd with Unix.Unix_error _ -> ());
    Store.close_cached_db ();
    Gitx.set_root orig_root;
    Gitx.write_guard := orig_guard;
    List.iter (fun r ->
      match !r with
      | Some (p, fd) -> safe_close fd; safe_unlink p
      | None -> ())
      [ out_ref; err_ref; in_ref ]
  in
  Fun.protect ~finally:cleanup (fun () ->
      let _, out_fd as out_pair = open_capture_file "out" in
      out_ref := Some out_pair;
      let _, err_fd as err_pair = open_capture_file "err" in
      err_ref := Some err_pair;
      let in_fd_opt =
        match stdin with
        | None -> None
        | Some data ->
            let _, fd as pair = open_capture_file "in" in
            in_ref := Some pair;
            write_fd_all fd data;
            Some fd
      in
      orig_stdout := Some (Unix.dup Unix.stdout);
      orig_stderr := Some (Unix.dup Unix.stderr);
      orig_stdin := Some (Unix.dup Unix.stdin);
      Db.with_env overrides (fun () ->
          flush stdout;
          flush stderr;
          Unix.dup2 out_fd Unix.stdout;
          Unix.dup2 err_fd Unix.stderr;
          (match in_fd_opt with
           | Some fd ->
               Unix.dup2 fd Unix.stdin;
               reset_stdin_channel ()
           | None -> ());
          (match cwd with Some dir -> Unix.chdir dir | None -> ());
          Store.close_cached_db ();
          let initial_root =
            match Db.getenv_opt "BP3_ROOT" with
            | Some r when r <> "" -> r
            | _ -> Sys.getcwd ()
          in
          Gitx.set_root initial_root;
          let exit_code = f () in
          flush stdout;
          flush stderr;
          let captured_out = read_fd_all out_fd in
          let captured_err = read_fd_all err_fd in
          { exit_code; stdout = captured_out; stderr = captured_err }))

let run_captured ?cwd ?env ?stdin argv =
  run_captured_fn ?cwd ?env ?stdin (fun () -> main argv)


