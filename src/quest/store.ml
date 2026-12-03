(* store — identity, plans, ledger fold: the truth layer. *)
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

(* Door and verb spellings across every bp3 door. A created
   quest or node carrying one of these slugs could never be
   addressed again (the token would parse as the door or
   verb instead), so creation refuses it; reads stay total. *)
let reserved_slugs = Names.all_doors @ Names.all_verbs

let check_creatable_r s =
  let open Syntax.Result_syntax in
  let* () = check_slug_r s in
  if List.mem s reserved_slugs then
    cli_usage ("reserved slug: " ^ s ^ " names a bp3 door or verb")
  else Ok ()

let check_creatable s = unwrap_cli_result (check_creatable_r s)

type decider = Agent | Human | Human_approved_llm_yolo

let decider_of_string = function
  | Some "human" -> Human
  | Some "human-approved-llm-yolo" -> Human_approved_llm_yolo
  | _ -> Agent

let decider_to_string = function
  | Agent -> "agent"
  | Human -> "human"
  | Human_approved_llm_yolo -> "human-approved-llm-yolo"

type identity = {
  harness : string; model : string; decider : decider; decider_human : bool;
  incomplete : bool; run_id : string option;
}

let run_id_of_env () =
  match Sys.getenv_opt "BP3_RUN_ID" with Some v when v <> "" -> Some v | _ -> None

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
  let h = Sys.getenv_opt "BP3_HARNESS" in
  (match h with
   | Some v when v <> "" ->
       if not (List.mem v ["muse-code"; "codex"; "muse"; "human"; "claude"; "pi"; "agy"]) then
         err Names.e_identity (`Assoc [("harness", json_str v)])
           "BP3_HARNESS must be one of muse-code, codex, muse, human, claude, pi, agy." 2
   | _ -> ());
  let decider = decider_of_string (Sys.getenv_opt "BP3_DECIDER") in
  let decider_human = (decider = Human) in
  let harness = match h with Some v when v <> "" -> v | _ -> "unknown" in
  let model =
    if decider_human then "none"
    else match Sys.getenv_opt "BP3_MODEL" with Some v when v <> "" -> v | _ -> "unknown" in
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

(* Section-aware YAML line parser (dag-contracts kinds.1): replaces the
   3-knob contains_sub heuristics with indentation-scoped key/value
   parsing so verify.required: false never flips grade.required. *)
let plan_knobs_from_text text =
  let lines = String.split_on_char '\n' text in
  let max_cycles = ref 1 in
  let grade_required = ref true in
  let verify_required = ref true in
  let auto_land = ref true in
  let section = ref "" in
  List.iter (fun raw ->
    let clean = strip_yaml_comment raw in
    let indent = leading_spaces clean in
    let t = String.trim clean in
    if t <> "" then begin
      if t = "stages:" || String.starts_with ~prefix:"stages:" t ||
         t = "edges:" || String.starts_with ~prefix:"edges:" t then
        err Names.e_invalid_plan (`Assoc []) "Plan contains stages:/edges: keys; plans carry knobs only." 1;
      match String.index_opt t ':' with
      | None -> ()
      | Some idx ->
          let key = String.trim (String.sub t 0 idx) in
          let value = String.trim (String.sub t (idx + 1) (String.length t - idx - 1)) in
          if indent = 0 || !section = "" then begin
            if indent = 0 then section := (if value = "" then key else "");
            (match key with
             | "max_cycles" -> (match int_of_string_opt value with Some n -> max_cycles := n | None -> ())
             | "grade.required" ->
                 if value = "false" then grade_required := false
                 else if value = "true" then grade_required := true
             | "verify" ->
                 if value = "optional" || value = "none" then verify_required := false
             | "land" ->
                 if value = "manual" then auto_land := false
                 else if value = "auto" then auto_land := true
             | _ -> ())
          end else begin
            match (!section, key) with
            | ("grade", "required") ->
                if value = "false" then grade_required := false
                else if value = "true" then grade_required := true
            | ("verify", "required") ->
                if value = "false" then verify_required := false
                else if value = "true" then verify_required := true
            | _ -> ()
          end
    end
  ) lines;
  { max_cycles = !max_cycles; grade_required = !grade_required;
    verify_required = !verify_required; auto_land = !auto_land }

let load_plan_file path =
  let full = Filename.concat (current_root ()) path in
  if not (Sys.file_exists full) then
    err Names.e_invalid_plan (`Assoc [("plan", json_str path)]) ("Plan file missing: " ^ path) 1;
  plan_knobs_from_text (read_file_or full "")

let quest_knobs quest_type = load_plan_file ("plans/" ^ quest_type ^ ".yaml")

let effective_knobs ~quest_type ~node_type =
  if node_type = "default" || node_type = "" then quest_knobs quest_type
  else load_plan_file ("plans/node-" ^ node_type ^ ".yaml")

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
  last_commit = None; node_type = "default"; node_kind = Code;
  approved_decider = None; approved_reason = "";
  explore_target = None; explore_max_iterations = None;
  explore_iterations = 0; explore_outcome = None;
}

let get_opt = Util.get_str_opt

(* The one compat mapping (mig.1, rename.1): pre-rename ledger
   strings fold to the new words here and nowhere else; new ledger
   lines already carry the new words. Verb/state words arrived in
   mig.1; the quest/node type keys arrived in rename.1. *)
let fold_edge = function
  | "submit" -> "handoff" | "review" -> "grade" | "check" -> "verify"
  | e -> e

let fold_state_name = function "submitted" -> "handed_off" | s -> s

(* Pre-rename type keys, read only here: a frozen ledger's create
   line names its plan with the old key; new lines use the new key. *)
let fold_type_key j new_key old_key default =
  match get_opt j new_key with
  | Some v -> v
  | None -> get_str j old_key default

(* Node-ID rename fold (followup.3 scope C): landed ledger
   text keeps exp- IDs; reads map them to node- IDs here. *)
let starts_with s p =
  let n = String.length p in
  String.length s >= n && String.sub s 0 n = p

let canon_node_id e =
  if starts_with e "exp-" then "node-" ^ String.sub e 4 (String.length e - 4)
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
        if to_ <> "" then s.st <- to_;
        s.cycle <- cyc;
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
        if edge = "resume" then begin s.bound <- None; s.has_bound <- false; s.grade_ok <- false; s.verify_ok <- false end;
        if edge = "approve" && to_ = "landed" then begin
          s.approved_decider <- get_opt j "decider";
          s.approved_reason <- get_str j "reason" ""
        end;
        if to_ = "blocked" then begin
          s.blocked_reason <- get_str j "reason" "";
          s.blocked_checkpoint <- get_opt j "checkpoint";
          s.blocked_since <- get_str j "ts" ""
        end
      with Yojson.Json_error _ | Yojson.Safe.Util.Type_error _ ->
        err Names.e_invalid_plan (`Assoc []) "Malformed ledger line." 1
  );
  (s, !quest_type, !depends_on)

let ledger_text branch path =
  match ref_tip branch with
  | None -> None
  | Some tip -> (match git_show tip path with Some t -> Some (tip, t) | None -> Some (tip, ""))

(* Canonical spellings come from Layout; legacy spellings fold
   here only, never in callers. *)
let first_existing_ref canon legacies =
  match List.find_opt (fun r -> ref_tip r <> None) (canon :: legacies) with
  | Some r -> r
  | None -> canon

let quest_branch q =
  first_existing_ref (Layout.quest_ref_of Layout.quest_ref_kind q)
    (List.map (fun k -> Layout.quest_ref_of k q) Layout.legacy_quest_ref_kinds)

let node_branch q e =
  first_existing_ref (Layout.node_ref_prefix_of Layout.node_ref_kind q ^ canon_node_id e)
    (List.map (fun k -> Layout.node_ref_prefix_of k q ^ legacy_node_id e)
       Layout.legacy_node_ref_kinds)

let quest_dir q = Layout.quest_dir q
let ledger_in dir = dir ^ "/" ^ Layout.ledger_file
let node_dir_under root dir q id = Layout.quest_dir_in root q ^ "/" ^ dir ^ "/" ^ id
let node_dir_in root q id = node_dir_under root Layout.nodes_dir q id
let quest_ledger_path q = ledger_in (quest_dir q)
let node_dir q e = node_dir_in Layout.quests_root q (canon_node_id e)
let node_ledger_path q e = ledger_in (node_dir q e)
let node_state_path q e = node_dir q e ^ "/" ^ Layout.state_file

(* Pre-rename ledger paths on the same branch: every legacy root x
   node folder name x node id spelling; canonical path excluded. *)
let all_roots = Layout.quests_root :: Layout.legacy_quests_roots
let legacy_quest_ledger_paths q =
  List.map (fun r -> ledger_in (Layout.quest_dir_in r q)) all_roots
  |> List.filter (fun p -> p <> quest_ledger_path q)
let legacy_node_ledger_paths q e =
  List.concat_map (fun r ->
      List.concat_map (fun dir ->
          List.map (fun id -> ledger_in (node_dir_under r dir q id))
            [canon_node_id e; legacy_node_id e])
        (Layout.nodes_dir :: Layout.legacy_nodes_dirs)) all_roots
  |> List.filter (fun p -> p <> node_ledger_path q e)

(* Renames never rewrote branch trees, so one tip can hold a ledger
   copy per era; ledgers are append-only, so the copy with the most
   lines is the newest. pick_longest is that rule, pure: among the
   (path, text) copies found, canonical first, most lines wins, a tie
   keeps the earlier copy, and no copy reads as empty at the
   canonical path. Returns (text, path). *)
let pick_longest canon found =
  let lines t = List.length (String.split_on_char '\n' (String.trim t)) in
  match found with
  | [] -> ("", canon)
  | first :: rest ->
      let (p, t) = List.fold_left (fun (bp, bt) (p, t) ->
          if lines t > lines bt then (p, t) else (bp, bt)) first rest in
      (t, p)

(* Read a ledger at its canonical path or any pre-rename path on the
   same branch. The third component names the path read, so appends
   write back to the same path. *)
let ledger_read branch canon legacy =
  match ref_tip branch with
  | None -> None
  | Some tip ->
      let found = List.filter_map (fun p ->
          match git_show tip p with Some t -> Some (p, t) | None -> None)
          (canon :: legacy) in
      let (t, p) = pick_longest canon found in
      Some (tip, t, p)

(* Every bp3 prefix lives under refs/heads/bp3/: list that once
   per cache epoch and filter in memory, instead of one
   for-each-ref per prefix (two per quest in the version scan). *)
let refs_cache : (int * string list) option ref = ref None
let list_refs prefix =
  let all = match !refs_cache with
    | Some (epoch, refs) when epoch = !cache_epoch -> refs
    | _ ->
        let out, code = git_out ["for-each-ref"; "--format=%(refname)"; Layout.ref_root] in
        let refs = if code <> 0 then [] else
          String.split_on_char '\n' out |> List.map String.trim |> List.filter (fun s -> s <> "") in
        refs_cache := Some (!cache_epoch, refs); refs in
  List.filter (fun r -> starts_with r prefix) all

let list_quests () =
  (* Legacy storage prefixes fold here only (Layout). *)
  let strip p r = String.sub r (String.length p) (String.length r - String.length p) in
  let dedup xs = List.fold_right (fun x acc -> if List.mem x acc then acc else x :: acc) xs [] in
  dedup (List.concat_map (fun k ->
      let p = Layout.quest_ref_prefix_of k in list_refs p |> List.map (strip p))
    (Layout.quest_ref_kind :: Layout.legacy_quest_ref_kinds))

let list_nodes q =
  let strip p r = String.sub r (String.length p) (String.length r - String.length p) in
  let dedup xs = List.fold_right (fun x acc -> if List.mem x acc then acc else x :: acc) xs [] in
  let under k = let p = Layout.node_ref_prefix_of k q in list_refs p |> List.map (strip p) in
  let canon = under Layout.node_ref_kind in
  let legacy = List.concat_map under Layout.legacy_node_ref_kinds |> List.map canon_node_id in
  dedup (canon @ legacy)

(* Scoped O(nodes in q) ref scan used by --fast reads: queries git
   for-each-ref only under refs/heads/bp3/{node,exp}/<q>/ instead of
   enumerating every historical quest ref in refs/heads/bp3/. *)
let list_nodes_direct q =
  let prefixes =
    Layout.node_ref_prefix_of Layout.node_ref_kind q
    :: List.map (fun k -> Layout.node_ref_prefix_of k q) Layout.legacy_node_ref_kinds in
  let out, code = git_out ("for-each-ref" :: "--format=%(refname)" :: prefixes) in
  let refs = if code <> 0 then [] else
    String.split_on_char '\n' out |> List.map String.trim |> List.filter (fun s -> s <> "") in
  let strip p r = String.sub r (String.length p) (String.length r - String.length p) in
  let dedup xs = List.fold_right (fun x acc -> if List.mem x acc then acc else x :: acc) xs [] in
  let under k =
    let p = Layout.node_ref_prefix_of k q in
    List.filter (fun r -> starts_with r p) refs |> List.map (strip p) in
  let canon = under Layout.node_ref_kind in
  let legacy = List.concat_map under Layout.legacy_node_ref_kinds |> List.map canon_node_id in
  dedup (canon @ legacy)

(* newest bp3_version stamped in any quest/node ledger in this repo *)
let newest_bp3_version () =
  let from_text acc text =
    List.fold_left (fun acc line ->
      try
        match Yojson.Safe.from_string line with
        | `Assoc fs ->
            (match List.assoc_opt "bp3_version" fs with
             | Some (`String v) ->
                 (match acc with
                  | Some cur when version_cmp (parse_version cur) (parse_version v) >= 0 -> acc
                  | _ -> Some v)
             | _ -> acc)
        | _ -> acc
      with Yojson.Json_error _ -> acc) acc (String.split_on_char '\n' text) in
  List.fold_left (fun acc q ->
    let acc = match ledger_read (quest_branch q) (quest_ledger_path q) (legacy_quest_ledger_paths q) with
      | Some (_, t, _) -> from_text acc t | None -> acc in
    List.fold_left (fun acc e ->
      match ledger_read (node_branch q e) (node_ledger_path q e) (legacy_node_ledger_paths q e) with
      | Some (_, t, _) -> from_text acc t | None -> acc) acc (list_nodes q))
    None (list_quests ())

(* One scan per process (each bp3 q call is one command). This process
   only stamps bp3_version, so its own writes cannot change the answer. *)
let version_ahead =
  let ahead = lazy (match newest_bp3_version () with
    | Some v when version_cmp (parse_version v) (parse_version bp3_version) > 0 -> Some v
    | _ -> None) in
  fun () -> Lazy.force ahead

let warnings_of id is_write =
  (if is_write && id.incomplete then ["W_IDENTITY_UNKNOWN"] else [])
  @ (match version_ahead () with Some _ -> ["W_VERSION_AHEAD"] | None -> [])

let fold_node q e =
  match ledger_read (node_branch q e) (node_ledger_path q e) (legacy_node_ledger_paths q e) with
  | None -> None
  | Some (tip, text, _) -> let (s, _, _) = fold_ledger text in Some (tip, s, text)

let fold_quest q =
  match ledger_read (quest_branch q) (quest_ledger_path q) (legacy_quest_ledger_paths q) with
  | None -> None
  | Some (tip, text, _) -> let (s, qt, deps) = fold_ledger text in Some (tip, s, qt, deps, text)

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

(* Built-in protected governance/gate paths (dag-contracts kinds.1):
   handoff refuses edits to these paths unless --allow-protected is set. *)
let default_protected_files =
  [ "GRADING.md"; "CONSTRAINTS.md"; "scripts/receipt"; "scripts/red-first" ]

let quest_json_path quest = quest_dir quest ^ "/quest.json"

let protected_files_for ~quest ~node =
  default_protected_files @ [ node_dir quest node ^ "/NODE.md"; quest_json_path quest ]

let protected_violations ~quest ~node ~allow_protected changed_paths =
  if allow_protected then []
  else
    let locked = protected_files_for ~quest ~node in
    List.filter (fun p -> List.mem p locked) changed_paths
    |> List.sort_uniq String.compare

(* Extract <other> from "docs/quests/<quest>/nodes/<other>/NODE.md". *)
let node_md_owner ~quest path =
  let prefix = quest_dir quest ^ "/" ^ Layout.nodes_dir ^ "/" in
  let suffix = "/NODE.md" in
  if starts_with path prefix && Filename.check_suffix path suffix then
    let start = String.length prefix in
    let len = String.length path - start - String.length suffix in
    if len > 0 then
      let other = String.sub path start len in
      if not (String.contains other '/') then Some other else None
    else None
  else None

(* Shared docs-only + downstream-todo NODE.md check for Research and
   Explore nodes (dag-contracts research.1):
   1. Any path outside docs/ is refused with E_DOC_ONLY_NODE (even with --allow-protected).
   2. Edits to own NODE.md or any non-todo node's NODE.md are refused with E_PROTECTED_FILE
      unless --allow-protected is set; edits to downstream todo NODE.md / QUEST.md are allowed. *)
let doc_only_violations ~quest ~self_node ~node_state_of ~allow_protected changed_paths =
  let non_docs =
    List.filter (fun p -> not (starts_with p "docs/")) changed_paths
    |> List.sort_uniq String.compare in
  if non_docs <> [] then Error (Names.e_doc_only_node, non_docs)
  else if allow_protected then Ok ()
  else
    let self_canon = canon_node_id self_node in
    let bad_nodes =
      List.filter (fun p ->
        match node_md_owner ~quest p with
        | None -> false
        | Some other ->
            canon_node_id other = self_canon ||
            node_state_of other <> Some "todo") changed_paths
      |> List.sort_uniq String.compare in
    if bad_nodes <> [] then Error (Names.e_protected_file, bad_nodes)
    else Ok ()

let state_yaml q e s =
  Printf.sprintf "quest: %s\nnode: %s\nstate: %s\ncycle: %d\ncommit: %s\n"
    q (canon_node_id e) s.st s.cycle (match s.last_commit with Some c -> c | None -> "none")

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

let append_node_line q e line new_state =
  let branch = node_branch q e in
  match ledger_read branch (node_ledger_path q e) (legacy_node_ledger_paths q e) with
  | None -> not_found "node" e
  | Some (tip, text, lpath) ->
      let new_text = (if String.trim text = "" then "" else
        (if text.[String.length text - 1] = '\n' then text else text ^ "\n")) ^ line ^ "\n" in
      commit_files ~branch ~base_tip:tip ~expect_tip:tip
        ~files:[(lpath, new_text); (node_state_path q e, state_yaml q e new_state)]
        ~msg:("bp3: " ^ canon_node_id e)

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

let dep_satisfied dep =
  match fold_quest dep with
  | None -> false
  | Some (_, qs, _, _, _) ->
      if qs.st = "deleted" then false
      else
        let nodes = list_nodes dep in
        nodes <> [] && List.for_all (fun e ->
          match fold_node dep e with Some (_, s, _) -> s.st = "landed" || s.st = "deleted" | None -> false) nodes

(* Pure dependency commit-ancestry check (dag-fsm-v2 ancestry.1):
   returns every landed dependency carrying a commit that is not an
   ancestor of [commit]. Deleted deps and commit-less deps are skipped. *)
let missing_ancestors ~is_ancestor ~fold_dep deps commit =
  List.filter_map (fun d ->
    match fold_dep d with
    | Some (st, Some dep_sha) when st = "landed" ->
        if is_ancestor dep_sha commit then None else Some (d, dep_sha)
    | _ -> None) deps

(* ---------- schedule and timing (mvp.3) ---------- *)
(* Node deps live in node ledger records (create and dep
   lines); ready-set waves, the ready set, starved sets,
   and per-node timing are derived on read from ledger
   timestamps and never written to any committed file. *)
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
(* Frozen entries are plain files, not state: read-only, dumb
   line parsing, malformed files degrade to [-] fields. *)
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

let parse_icebox_md slug text =
  let lines = String.split_on_char '\n' text in
  let fm_lines = match lines with
    | first :: rest when String.trim first = "---" ->
        let rec take acc = function
          | [] -> []
          | l :: _ when String.trim l = "---" -> List.rev acc
          | l :: r -> take (l :: acc) r in
        take [] rest
    | _ -> [] in
  let field k =
    let rec go = function
      | [] -> None
      | l :: r ->
          (match String.index_opt l ':' with
           | Some i when String.trim (String.sub l 0 i) = k ->
               let v = String.trim (String.sub l (i + 1) (String.length l - i - 1)) in
               if v = "" then None else Some v
           | _ -> go r) in
    go fm_lines in
  let or_dash = function Some v -> v | None -> "-" in
  let promoted = match field "promoted" with Some "null" -> None | other -> other in
  let title =
    let rec go = function
      | [] -> "-"
      | l :: r when String.length l >= 2 && String.sub l 0 2 = "# " ->
          let t = String.trim (String.sub l 2 (String.length l - 2)) in
          if t = "" then go r else t
      | _ :: r -> go r in
    go lines in
  { slug; date = or_dash (field "date"); status = or_dash (field "status");
    promoted; title; text }

let parse_icebox_entry slug text =
  let trimmed = String.trim text in
  if String.length trimmed > 0 && trimmed.[0] = '{' then
    parse_icebox_json slug text
  else
    parse_icebox_md slug text

(* Pure selector: keep *.json and *.md (excluding README.md), dedup by stem
   with .json taking precedence over legacy .md, sorted by stem. *)
let select_icebox_files names =
  let tbl = Hashtbl.create 16 in
  List.iter (fun n ->
    if n <> "README.md" then
      let is_json = Filename.check_suffix n ".json" in
      let is_md = Filename.check_suffix n ".md" in
      if is_json || is_md then begin
        let stem = Filename.remove_extension n in
        match Hashtbl.find_opt tbl stem with
        | None -> Hashtbl.replace tbl stem (n, is_json)
        | Some (_, prev_json) ->
            if is_json && not prev_json then Hashtbl.replace tbl stem (n, true)
      end) names;
  Hashtbl.fold (fun stem (fname, _) acc -> (stem, fname) :: acc) tbl []
  |> List.sort (fun (a, _) (b, _) -> String.compare a b)

let list_icebox_entries () =
  let dir = Filename.concat (current_root ()) Layout.icebox_dir in
  let names = try Array.to_list (Sys.readdir dir) with Sys_error _ -> [] in
  names
  |> List.filter (fun n ->
      not (try Sys.is_directory (Filename.concat dir n) with Sys_error _ -> false))
  |> select_icebox_files
  |> List.map (fun (stem, fname) ->
       parse_icebox_entry stem (read_file_or (Filename.concat dir fname) ""))

let icebox_matches e terms =
  let hay = String.lowercase_ascii (e.slug ^ "\n" ^ e.title ^ "\n" ^ e.text) in
  List.for_all (fun t -> contains_sub hay (String.lowercase_ascii t)) terms

let icebox_entry_json e =
  `Assoc [("slug", json_str e.slug); ("date", json_str e.date);
          ("status", json_str e.status);
          ("promoted", (match e.promoted with Some p -> json_str p | None -> `Null));
          ("title", json_str e.title)]

