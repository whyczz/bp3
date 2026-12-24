(* Warden deterministic plug engine (warden-v0 plugs.1):
   12 composable, pure OCaml plugs across two layers:
   - Layer 1 (Git, 8 plugs + block-edge human_steer): always runs over
     ledger entries, metrics samples, quest.json active statuses, open desks,
     and post-land commits.
   - Layer 2 (Session, 4 plugs): runs automatically when joined Tx session
     traces are present (or skipped when traces = []).
   Zero I/O, zero git calls, zero mutation. *)

type layer = Git | Session
type severity = Major | Minor

type finding = {
  rule : string;
  layer : layer;
  severity : severity;
  quest : string;
  node : string;
  cycle : int;
  observed : string;
  threshold : string;
  evidence_ref : string;
  summary : string;
}

type ledger_entry = {
  le_ts : string;
  le_edge : string;
  le_to : string;
  le_cycle : int;
  le_commit : string option;
  le_verdict : string;
  le_reason : string;
  le_decider : string;
  le_refused : bool;
  le_error_code : string;
  le_rule_ids : string list;
  le_mechanical : bool;
}

type feedback_record = {
  fb_quest : string;
  fb_rule_ids : string list;
  fb_applied_shas : string list;
}

type planned_gate = {
  pg_quest : string;
  pg_node : string;
  pg_kind : string;
  pg_cycle : int;
  pg_decider : string;
  pg_reason : string;
}

type node_evidence = {
  ne_node : string;
  ne_kind : string;
  ne_state : string;
  ne_entries : ledger_entry list;
  ne_samples : Metrics.sample list;
  ne_diff_churn : (int * int) option;
  ne_lane : string option;
  ne_code_files : int option;
}

type desk_info = {
  di_run_id : string;
  di_quest : string;
  di_node : string;
  di_path : string;
  di_missing : bool;
}

type commit_file = {
  cf_path : string;
  cf_status : string;
  cf_mode : string;
  cf_churn : (int * int) option;
}

type post_land_commit = {
  plc_sha : string;
  plc_subject : string;
  plc_ts : float option;
  plc_files : commit_file list option;
  plc_patch : string option;
}

type quest_evidence = {
  qe_quest : string;
  qe_target_kind : Red_ink.target_kind;
  qe_nodes : node_evidence list;
  qe_open_desks : desk_info list;
  qe_post_land_commits : post_land_commit list;
  qe_traces : Tx.joined_trace list;
  qe_scratchpad_gotchas : Scratchpad.entry list;
  qe_quest_spec : Quest_spec.t option;
  qe_red_ink_events : Red_ink.event list;
  qe_red_ink_current_items : string list;
  qe_red_ink_current_metrics : Red_ink.spec_metrics option;
  qe_red_ink_human_turns : Tx.human_turn list;
}

type stacked_ancestor_edge = {
  sa_ancestor : string;
  sa_successor : string option;
  sa_ancestor_goal_fin : bool;
  sa_merged_into_target : bool;
  sa_is_git_ancestor : bool;
}

type evidence = {
  ev_scope : string;
  ev_active_quests : string list;
  ev_parallel_waves : string list list;
  ev_stacked_edges : stacked_ancestor_edge list;
  ev_quests : quest_evidence list;
  ev_has_repo_config : bool;
  ev_grade_wall_s : float option;
  ev_execution_graders : Backpack.execution_graders;
  ev_human_turns_count : int;
  ev_feedback_records : feedback_record list;
  ev_warnings : Metrics_io.transcript_warning list;
}

(* ---------- ledger entry parsing ---------- *)

let str_field k j =
  match j with
  | `Assoc fs -> (match List.assoc_opt k fs with Some (`String s) -> s | _ -> "")
  | _ -> ""

let str_opt_field k j =
  match j with
  | `Assoc fs -> (match List.assoc_opt k fs with Some (`String s) when s <> "" -> Some s | _ -> None)
  | _ -> None

let int_field k default j =
  match j with
  | `Assoc fs -> (match List.assoc_opt k fs with Some (`Int n) -> n | _ -> default)
  | _ -> default

let bool_field k j =
  match j with
  | `Assoc fs -> (match List.assoc_opt k fs with Some (`Bool b) -> b | _ -> false)
  | _ -> false

let str_list_field k j =
  match j with
  | `Assoc fs ->
      (match List.assoc_opt k fs with
       | Some (`List xs) ->
           List.filter_map (function `String s when String.trim s <> "" -> Some (String.trim s) | _ -> None) xs
       | _ -> [])
  | _ -> []

let is_hex_char c =
  (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')

let is_hex_sha s =
  let n = String.length s in
  n >= 7 && n <= 40 && String.for_all is_hex_char s

let is_sha_punct = function
  | '`' | '.' | ',' | ';' | ':' | '(' | ')' | '[' | ']' | '\'' | '"' -> true
  | _ -> false

let strip_sha_punct s =
  let n = String.length s in
  let rec left i = if i < n && is_sha_punct s.[i] then left (i + 1) else i in
  let rec right j = if j >= 0 && is_sha_punct s.[j] then right (j - 1) else j in
  let l = left 0 in
  let r = right (n - 1) in
  if l > r then "" else String.sub s l (r - l + 1)

let extract_applied_shas disposition =
  let s = String.lowercase_ascii (String.trim disposition) in
  let rest_opt =
    if String.starts_with ~prefix:"applied:" s then
      Some (String.sub s 8 (String.length s - 8))
    else if String.starts_with ~prefix:"applied " s then
      Some (String.sub s 8 (String.length s - 8))
    else None in
  match rest_opt with
  | None -> []
  | Some rest ->
      rest
      |> String.map (fun c -> if c = ',' || c = '\t' || c = '\n' || c = '\r' then ' ' else c)
      |> String.split_on_char ' '
      |> List.filter_map (fun raw ->
           let tok = strip_sha_punct raw in
           if is_hex_sha tok then Some tok else None)
      |> List.sort_uniq String.compare

let parse_feedback_json ~quest text =
  try
    let j = Yojson.Safe.from_string text in
    let top_ids = str_list_field "rule_ids" j in
    let finding_ids =
      match j with
      | `Assoc fs ->
          (match List.assoc_opt "findings" fs with
           | Some (`List xs) ->
               List.filter_map (fun item ->
                 let r = str_field "rule_id" item in
                 if r <> "" then Some r
                 else
                   let r2 = str_field "rule" item in
                   if r2 <> "" then Some r2 else None) xs
           | _ -> [])
      | _ -> [] in
    let applied_shas =
      match j with
      | `Assoc fs ->
          (match List.assoc_opt "proposals" fs with
           | Some (`List xs) ->
               xs
               |> List.concat_map (fun item -> extract_applied_shas (str_field "disposition" item))
               |> List.sort_uniq String.compare
           | _ -> [])
      | _ -> [] in
    let all = List.sort_uniq String.compare (top_ids @ finding_ids) in
    Some { fb_quest = quest; fb_rule_ids = all; fb_applied_shas = applied_shas }
  with Yojson.Json_error _ -> None

let extract_error_code j edge reason =
  let candidates = [ str_field "code" j; str_field "error_code" j; str_field "error" j ] in
  let first_e = List.find_opt (fun s -> String.starts_with ~prefix:"E_" s) candidates in
  match first_e with
  | Some c -> c
  | None ->
      if edge = "refused" || bool_field "refused" j then
        (match String.split_on_char ' ' (String.trim reason) with
         | tok :: _ when String.starts_with ~prefix:"E_" tok -> tok
         | _ ->
             let c = str_field "code" j in
             if c <> "" then c else "E_REFUSED")
      else ""

let entries_of_text text =
  String.split_on_char '\n' text
  |> List.filter_map (fun ln ->
         let ln = String.trim ln in
         if ln = "" then None
         else
           try
             let j = Yojson.Safe.from_string ln in
             let raw_edge = str_field "edge" j in
             let edge = Store.fold_edge raw_edge in
             let reason = str_field "reason" j in
             let err_code = extract_error_code j raw_edge reason in
             let refused = raw_edge = "refused" || bool_field "refused" j || err_code <> "" in
             let verdict = str_field "verdict" j in
             let le_mechanical =
               edge = "grade" && verdict = "needs_fix" && str_field "fix_class" j = "mechanical" in
             Some {
               le_ts = str_field "ts" j;
               le_edge = edge;
               le_to = Store.fold_state_name (str_field "to" j);
               le_cycle = int_field "cycle" 1 j;
               le_commit = str_opt_field "commit" j;
               le_verdict = verdict;
               le_reason = reason;
               le_decider = str_field "decider" j;
               le_refused = refused;
               le_error_code = err_code;
               le_rule_ids = str_list_field "rule_ids" j;
               le_mechanical;
             }
           with Yojson.Json_error _ -> None)

(* Pair each grade entry with the cycle of its preceding handoff so
   needs_fix lines (which carry cycle + 1 in bp3 ledgers) report the
   cycle actually bounced. *)
let grade_entries_with_cycle entries =
  let rec go last_c acc = function
    | [] -> List.rev acc
    | e :: rest when e.le_refused -> go last_c acc rest
    | e :: rest when e.le_edge = "handoff" -> go (Some e.le_cycle) acc rest
    | e :: rest when e.le_edge = "grade" ->
        let c = Option.value last_c ~default:e.le_cycle in
        go None ((c, e) :: acc) rest
    | _ :: rest -> go last_c acc rest in
  go None [] entries

let contains_ci haystack needle =
  Tx.contains (String.lowercase_ascii haystack) (String.lowercase_ascii needle)

let short_sha s = String.sub s 0 (min 7 (String.length s))

(* ---------- Layer 1 plugs (git/repo) ---------- *)

(* 1. multi_active_quest: > 1 independent active quest execution unit in bp3.sqlite
   (active quests sharing a verified disjoint parallel map wave count as 1 unit;
   active goal_fin ancestors merged into target_branch or folded into an active
   dependent quest whose git history carries their commits do not count as an
   extra independent unit). *)
let count_active_units ~stacked_edges ~active ~parallel_waves =
  let uniq_active = List.sort_uniq String.compare active in
  let target_merged =
    stacked_edges
    |> List.filter_map (fun (e : stacked_ancestor_edge) ->
         if e.sa_ancestor_goal_fin && e.sa_merged_into_target then Some e.sa_ancestor
         else None)
    |> List.sort_uniq String.compare in
  let active_after_target =
    List.filter (fun q -> not (List.mem q target_merged)) uniq_active in
  let folded_into_succ =
    stacked_edges
    |> List.filter_map (fun (e : stacked_ancestor_edge) ->
         if e.sa_ancestor_goal_fin && e.sa_is_git_ancestor then
           match e.sa_successor with
           | Some succ when succ <> e.sa_ancestor && List.mem succ active_after_target ->
               Some e.sa_ancestor
           | _ -> None
         else None)
    |> List.sort_uniq String.compare in
  let init_uncovered =
    let rem = List.filter (fun q -> not (List.mem q folded_into_succ)) active_after_target in
    if rem = [] && active_after_target <> [] then [ List.hd active_after_target ]
    else rem in
  let (units, remaining) =
    List.fold_left (fun (units, uncovered) group ->
      let hit =
        group
        |> List.sort_uniq String.compare
        |> List.filter (fun q -> List.mem q uncovered) in
      if List.length hit >= 2 then
        let uncovered' = List.filter (fun q -> not (List.mem q hit)) uncovered in
        (units + 1, uncovered')
      else
        (units, uncovered))
      (0, init_uncovered) parallel_waves in
  units + List.length remaining

let plug_multi_active_quest ev =
  let active = List.sort_uniq String.compare ev.ev_active_quests in
  let n = List.length active in
  if n <= 1 then []
  else
    let units =
      count_active_units ~stacked_edges:ev.ev_stacked_edges ~active
        ~parallel_waves:ev.ev_parallel_waves in
    if units > 1 then
      let observed =
        if units = n then Printf.sprintf "%d active quests" n
        else Printf.sprintf "%d active quests (%d independent units)" n units in
      [ { rule = "multi_active_quest"; layer = Git; severity = Major;
          quest = ""; node = ""; cycle = 0;
          observed;
          threshold = "> 1 active quest";
          evidence_ref = "repo:docs/quests";
          summary = Printf.sprintf "%d quests are active (%d independent units: %s)"
            n units (String.concat ", " active) } ]
    else []

(* 1b. missing_repo_config: backpack.json absent at repo root (minor repo-hygiene) *)
let plug_missing_repo_config ev =
  if ev.ev_has_repo_config then []
  else
    [ { rule = "missing_repo_config"; layer = Git; severity = Minor;
        quest = ""; node = ""; cycle = 0;
        observed = Layout.manifest_file ^ " absent";
        threshold = Layout.manifest_file ^ " present at repo root";
        evidence_ref = "repo:" ^ Layout.manifest_file;
        summary = Layout.manifest_file ^ " missing at repo root; run bp3 init-repo" } ]

(* 2. cycle_outlier (Ticket #133): > 2 distinct handed-off attempt cycles
      (never raw grade.le_cycle or blocked-only cycles) or any cycle's grade
      time (preferring grade.active_s per cycle, falling back to grade.wall_s)
      > limit, where limit is explicit ev.ev_grade_wall_s verbatim (Some cap)
      or role-scaled default (300s for 1-2 roles, 300 + 150 * (n_roles - 2)
      for >= 3). *)
type time_kind = Active | Wall | Mixed

let time_label = function Active -> "active" | Wall -> "wall" | Mixed -> "mixed"

let pick_cycle_time ~prefix ~cycle (samples : Metrics.sample list) =
  let max_of metric =
    List.fold_left (fun acc (s : Metrics.sample) ->
        if s.cycle = cycle && s.metric = metric then
          match acc with None -> Some s.value | Some v -> Some (Float.max v s.value)
        else acc) None samples in
  match max_of (prefix ^ ".active_s") with
  | Some v -> Some (v, Active)
  | None -> Option.map (fun v -> (v, Wall)) (max_of (prefix ^ ".wall_s"))

let sum_cycle_metric ~cycle metric (samples : Metrics.sample list) =
  List.fold_left (fun acc (s : Metrics.sample) ->
      if s.cycle = cycle && s.metric = metric then acc +. s.value else acc) 0. samples

let cycle_time_for ~prefix ~require_positive_active ~cycle (samples : Metrics.sample list) =
  let act_m = prefix ^ ".active_s" and wall_m = prefix ^ ".wall_s" in
  let has_act = List.exists (fun (s : Metrics.sample) -> s.cycle = cycle && s.metric = act_m) samples in
  let act_v = if has_act then sum_cycle_metric ~cycle act_m samples else 0. in
  if has_act && (not require_positive_active || act_v > 0.) then
    Some (act_v, Active)
  else if List.exists (fun (s : Metrics.sample) -> s.cycle = cycle && s.metric = wall_m) samples then
    Some (sum_cycle_metric ~cycle wall_m samples, Wall)
  else None

let kind_of_paired ~prefix ~require_positive_active cycles samples =
  let any_act, any_wall =
    List.fold_left (fun (a, w) c ->
        match cycle_time_for ~prefix ~require_positive_active ~cycle:c samples with
        | Some (_, Active) -> (true, w)
        | Some (_, Wall) -> (a, true)
        | _ -> (a, w)) (false, false) cycles in
  match any_act, any_wall with
  | true, true -> Mixed
  | true, false -> Active
  | false, _ -> Wall

type attempt_summary = {
  as_max_cycle : int;
  as_handoff_cycles : int list;
  as_blocked_only_cycles : int list;
}

let classify_node_attempts (entries : ledger_entry list) : attempt_summary =
  let non_refused = List.filter (fun e -> not e.le_refused) entries in
  let as_max_cycle =
    List.fold_left (fun acc e -> max acc e.le_cycle) 0 non_refused in
  let as_handoff_cycles =
    non_refused
    |> List.filter_map (fun e -> if e.le_edge = "handoff" then Some e.le_cycle else None)
    |> List.sort_uniq Int.compare in
  let blocked_cycles =
    non_refused
    |> List.filter_map (fun e ->
           if e.le_edge = "block" || e.le_to = "blocked" then Some e.le_cycle else None)
    |> List.sort_uniq Int.compare in
  let as_blocked_only_cycles =
    List.filter (fun c -> not (List.mem c as_handoff_cycles)) blocked_cycles in
  { as_max_cycle; as_handoff_cycles; as_blocked_only_cycles }

(* Pure Layer-1 role and grade-wall resolution (Ticket #40):
   Prefer persisted grade.roles samples (pure SQLite metrics, identical under
   --no-sessions), falling back to configured quest.json lane role count. *)
let node_role_count ~graders (qe : quest_evidence) node =
  match Option.bind qe.qe_quest_spec (fun spec -> Quest_spec.find_node spec node) with
  | None -> 1
  | Some ns ->
      max 1 (List.length (Backpack.graders_for_lane ~graders ns.Quest_spec.lane))

let max_roles_in_samples ?cycle (samples : Metrics.sample list) =
  List.fold_left (fun acc (s : Metrics.sample) ->
      let cycle_ok = match cycle with None -> true | Some c -> s.cycle = c in
      if cycle_ok && s.metric = "grade.roles" && s.value >= 1. then
        let n = int_of_float (Float.round s.value) in
        match acc with None -> Some n | Some prev -> Some (max prev n)
      else acc)
    None samples

let effective_role_count ~graders (qe : quest_evidence) (ne : node_evidence) =
  match max_roles_in_samples ne.ne_samples with
  | Some n -> n
  | None -> node_role_count ~graders qe ne.ne_node

let metrics_edges_of_entries (entries : ledger_entry list) : Metrics.edge list =
  entries
  |> List.filter (fun e -> not e.le_refused)
  |> List.map (fun e ->
         { Metrics.e_ts = e.le_ts; e_edge = e.le_edge; e_cycle = e.le_cycle;
           e_commit = e.le_commit; e_to = e.le_to; e_decider = e.le_decider;
           e_mechanical = e.le_mechanical;
           e_session_id = None;
           e_skip_verify = None })

let node_explicit_lane (qe : quest_evidence) (ne : node_evidence) =
  match Option.bind qe.qe_quest_spec (fun spec -> Quest_spec.find_node spec ne.ne_node) with
  | Some ns -> if ns.Quest_spec.lane_explicit then Some ns.Quest_spec.lane else None
  | None -> None

let expected_roles_for_node_cycle ~graders (qe : quest_evidence) (ne : node_evidence) ~cycle =
  let edges = metrics_edges_of_entries ne.ne_entries in
  let prev_mechanical = Metrics.prev_grade_mechanical ~edges ~cycle in
  let explicit_lane =
    if prev_mechanical then None else node_explicit_lane qe ne in
  Metrics.expected_roles_for_cycle ~graders ~explicit_lane ~prev_mechanical

let effective_cycle_roles ~graders (qe : quest_evidence) (ne : node_evidence) ~cycle =
  match max_roles_in_samples ~cycle ne.ne_samples with
  | Some n -> n
  | None ->
      (match expected_roles_for_node_cycle ~graders qe ne ~cycle with
       | (_ :: _) as rs -> List.length rs
       | [] -> effective_role_count ~graders qe ne)

let partial_grade_roles ~graders (qe : quest_evidence) (ne : node_evidence) :
    (int * string list * string list) list =
  let edges = metrics_edges_of_entries ne.ne_entries in
  let grade_cycles =
    Metrics.grade_spans edges
    |> List.map (fun (sp : Metrics.grade_span) -> sp.g_cycle)
    |> List.sort_uniq Int.compare in
  List.filter_map (fun cycle ->
      let has_grade_c =
        List.exists (fun (s : Metrics.sample) ->
            s.cycle = cycle && String.starts_with ~prefix:"grade." s.metric) ne.ne_samples in
      if not has_grade_c then None
      else
        let expected = expected_roles_for_node_cycle ~graders qe ne ~cycle in
        if expected = [] then None
        else
          let cc = Metrics.cycle_coverage ~expected ~samples:ne.ne_samples ~cycle in
          if cc.cc_complete then None
          else Some (cycle, cc.cc_measured, cc.cc_missing))
    grade_cycles

let effective_grade_wall_s ~explicit ~n_roles =
  match explicit with
  | Some cap -> cap
  | None ->
      let r = max 1 n_roles in
      if r >= 3 then 300. +. 150. *. float_of_int (r - 2)
      else 300.

let plug_cycle_outlier ev =
  List.concat_map (fun qe ->
      List.filter_map (fun ne ->
          let att = classify_node_attempts ne.ne_entries in
          let n_attempts = List.length att.as_handoff_cycles in
          let last_attempt_cycle = List.fold_left max 0 att.as_handoff_cycles in
          let grade_cycles =
            ne.ne_samples
            |> List.filter_map (fun (s : Metrics.sample) ->
                   if s.metric = "grade.active_s" || s.metric = "grade.wall_s" then Some s.cycle
                   else None)
            |> List.sort_uniq Int.compare in
          let slow_over =
            List.fold_left (fun acc c ->
                match pick_cycle_time ~prefix:"grade" ~cycle:c ne.ne_samples with
                | None -> acc
                | Some (v, kind) ->
                    let n_roles = effective_cycle_roles ~graders:ev.ev_execution_graders qe ne ~cycle:c in
                    let limit = effective_grade_wall_s ~explicit:ev.ev_grade_wall_s ~n_roles in
                    if v > limit then
                      match acc with
                      | None -> Some (c, v, kind, limit)
                      | Some (_, best_v, _, best_lim) ->
                          if (v -. limit) > (best_v -. best_lim) then Some (c, v, kind, limit) else acc
                    else acc)
              None grade_cycles in
          if n_attempts > 2 then
            let extra = match slow_over with
              | Some (_, v, kind, _) -> Printf.sprintf " (max grade %s %.0fs)" (time_label kind) v
              | None -> "" in
            let n_blocked = List.length att.as_blocked_only_cycles in
            let observed =
              if n_blocked = 0 then Printf.sprintf "%d cycles" n_attempts
              else Printf.sprintf "%d attempt cycles (%d blocked-only)" n_attempts n_blocked in
            let summary =
              if n_blocked = 0 then Printf.sprintf "node took %d cycles%s" n_attempts extra
              else
                Printf.sprintf "node took %d handed-off attempts (%d blocked-only cycle%s)%s"
                  n_attempts n_blocked (if n_blocked = 1 then "" else "s") extra in
            Some { rule = "cycle_outlier"; layer = Git; severity = Major;
                   quest = qe.qe_quest; node = ne.ne_node; cycle = last_attempt_cycle;
                   observed;
                   threshold = "> 2 cycles";
                   evidence_ref = Printf.sprintf "ledger:%s:c%d" ne.ne_node last_attempt_cycle;
                   summary }
          else match slow_over with
            | Some (c, v, kind, limit) ->
                let lbl = time_label kind in
                Some { rule = "cycle_outlier"; layer = Git; severity = Major;
                       quest = qe.qe_quest; node = ne.ne_node; cycle = c;
                       observed = Printf.sprintf "%.0fs grade %s" v lbl;
                       threshold = Printf.sprintf "> %.0fs grade %s" limit lbl;
                       evidence_ref = Printf.sprintf "metrics:%s:c%d" ne.ne_node c;
                       summary = Printf.sprintf "grade cycle %d took %.0fs %s (> %.0fs)" c v lbl limit }
            | None -> None) qe.qe_nodes) ev.ev_quests

(* 3. minor_only_bounce: needs_fix with [minor] and neither [critical] nor [major] *)
let plug_minor_only_bounce ev =
  List.concat_map (fun qe ->
      List.concat_map (fun ne ->
          List.filter_map (fun (c, e) ->
              if e.le_verdict = "needs_fix"
                 && contains_ci e.le_reason "[minor]"
                 && not (contains_ci e.le_reason "[critical]")
                 && not (contains_ci e.le_reason "[major]") then
                Some { rule = "minor_only_bounce"; layer = Git; severity = Minor;
                       quest = qe.qe_quest; node = ne.ne_node; cycle = c;
                       observed = "needs_fix ([minor] only)";
                       threshold = "no [critical]/[major]";
                       evidence_ref = Printf.sprintf "ledger:%s:c%d" ne.ne_node c;
                       summary = Printf.sprintf "cycle %d bounced on [minor]-only finding(s)" c }
              else None) (grade_entries_with_cycle ne.ne_entries)) qe.qe_nodes) ev.ev_quests

(* 4. vacuous_test_bounce: needs_fix mentioning vacuous/tautological/can't-fail
   tests or explicit mutant-survival/unkilled findings (never bare "mutant",
   unscoped "*_kill" process-cleanup bugs, production vacuous-predicate bugs
   (#156), FIX-clause mutant suggestions (#161), or cross-finding pairings). *)
let unconditional_weakness_terms = [ "can't fail"; "cannot fail"; "stays green" ]

let test_scoped_weakness_terms = [ "vacuous"; "tautolog" ]

let explicit_mutant_kill_cues = [
  "surviv"; "not killed"; "unkilled";
  "killed 0/"; "0/1";
  "fails to kill"; "does not kill"; "doesn't kill"; "did not kill";
  "never fail";
]

let test_subject_words = [
  "test"; "tests"; "testing"; "tested";
  "assert"; "asserts"; "assertion"; "assertions"; "asserting";
  "fixture"; "fixtures"; "suite"; "suites"; "spec"; "specs";
  "probe"; "probes";
]

let test_subject_substrings = [
  "test_"; "_test."; ".test."; "test/"; "tests/";
  "expect("; "assert_";
  "still passed"; "still passes"; "passes even"; "passed even";
  "passes when"; "passed when"; "pass when"; "without failing"; "never fail";
]

let fix_clause_headers = [
  "suggested fix:"; "remediation:"; "recommendation:"; "fix:";
]

let is_ascii_word_char c =
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
  || (c >= '0' && c <= '9') || c = '_'

let matches_at s i prefix =
  let plen = String.length prefix in
  let slen = String.length s in
  if i + plen > slen then false
  else
    let rec go j =
      if j = plen then true
      else if s.[i + j] <> prefix.[j] then false
      else go (j + 1) in
    go 0

let has_prose_word lower word =
  let n = String.length word and m = String.length lower in
  let rec from i =
    match Tx.find_from lower i word with
    | None -> false
    | Some j ->
        ((j = 0 || not (is_ascii_word_char lower.[j - 1]))
         && (j + n = m || not (is_ascii_word_char lower.[j + n])))
        || from (j + 1) in
  n > 0 && from 0

let strip_fix_clause item =
  let n = String.length item in
  let lower = String.lowercase_ascii item in
  let rec scan i =
    if i >= n then item
    else if i > 0 && (is_ascii_word_char item.[i - 1] || item.[i - 1] = '-') then scan (i + 1)
    else if List.exists (matches_at lower i) fix_clause_headers then
      String.sub item 0 i
    else scan (i + 1) in
  scan 0

let has_test_subject body =
  let lower = String.lowercase_ascii body in
  List.exists (has_prose_word lower) test_subject_words
  || List.exists (Tx.contains lower) test_subject_substrings

let split_finding_items scope =
  let n = String.length scope in
  let lower = String.lowercase_ascii scope in
  let is_digit c = c >= '0' && c <= '9' in
  let is_hws c = c = ' ' || c = '\t' in
  let is_sep_boundary i =
    let rec back j =
      if j <= 0 then true
      else if is_hws scope.[j - 1] then back (j - 1)
      else match scope.[j - 1] with '\n' | '\r' | ';' | '|' -> true | _ -> false in
    back i in
  let numbered_prefix_end i =
    let rec digits j = if j < n && is_digit scope.[j] then digits (j + 1) else j in
    let j = digits i in
    if j > i && j + 1 < n && scope.[j] = '.' && is_hws scope.[j + 1] then Some (j + 2)
    else None in
  let bullet_prefix_end i =
    if i + 1 < n && (scope.[i] = '-' || scope.[i] = '*') && is_hws scope.[i + 1] then Some (i + 2)
    else None in
  let severity_tag_len i =
    if matches_at lower i "[critical]" then Some 10
    else if matches_at lower i "[major]" then Some 7
    else if matches_at lower i "[minor]" then Some 7
    else None in
  let line_indent i =
    let rec back j k =
      if j <= 0 then Some k
      else if is_hws scope.[j - 1] then back (j - 1) (k + 1)
      else if scope.[j - 1] = '\n' || scope.[j - 1] = '\r' then Some k
      else None in
    back i 0 in
  let has_fix_header_in s =
    let sl = String.length s and l = String.lowercase_ascii s in
    let rec go j =
      if j >= sl then false
      else if j > 0 && (is_ascii_word_char s.[j - 1] || s.[j - 1] = '-') then go (j + 1)
      else if List.exists (matches_at l j) fix_clause_headers then true
      else go (j + 1) in
    go 0 in
  let is_item_start ~cur_start i =
    if i = 0 || not (is_sep_boundary i) then None
    else
      match numbered_prefix_end i with
      | Some e -> Some e
      | None ->
          let bullet =
            match line_indent i with
            | Some ind ->
                let ind_fix_sub =
                  ind >= 2 && has_fix_header_in (String.sub scope cur_start (i - cur_start)) in
                if ind_fix_sub then None else bullet_prefix_end i
            | None -> None in
          (match bullet with
           | Some e -> Some e
           | None -> Option.map (fun l -> i + l) (severity_tag_len i)) in
  let skip_prefix_sev i =
    let rec ws j = if j < n && is_hws scope.[j] then ws (j + 1) else j in
    let j = ws i in
    match severity_tag_len j with Some l -> j + l | None -> j in
  let rec scan i cur_start acc =
    if i >= n then
      let piece = String.trim (String.sub scope cur_start (n - cur_start)) in
      let out = if piece = "" then acc else piece :: acc in
      List.rev out
    else if i + 2 < n && scope.[i] = ' ' && scope.[i + 1] = '|' && scope.[i + 2] = ' ' then
      let piece = String.trim (String.sub scope cur_start (i - cur_start)) in
      let acc = if piece = "" then acc else piece :: acc in
      scan (i + 3) (i + 3) acc
    else
      match is_item_start ~cur_start i with
      | Some next_i ->
          let piece = String.trim (String.sub scope cur_start (i - cur_start)) in
          let acc = if piece = "" then acc else piece :: acc in
          let advance = skip_prefix_sev next_i in
          scan advance i acc
      | None -> scan (i + 1) cur_start acc in
  let start_i =
    match numbered_prefix_end 0 with
    | Some e -> skip_prefix_sev e
    | None ->
        (match bullet_prefix_end 0 with
         | Some e -> skip_prefix_sev e
         | None -> (match severity_tag_len 0 with Some l -> l | None -> 0)) in
  match scan start_i 0 [] with
  | [] -> [ scope ]
  | items -> items

let find_vacuous_signal_in_item item =
  let body = strip_fix_clause item in
  match List.find_opt (contains_ci body) unconditional_weakness_terms with
  | Some term -> Some term
  | None ->
      (match List.find_opt (contains_ci body) test_scoped_weakness_terms with
       | Some term when has_test_subject body -> Some term
       | _ ->
           let lower = String.lowercase_ascii body in
           if has_prose_word lower "mutant" || has_prose_word lower "mutants" then
             match List.find_opt (contains_ci body) explicit_mutant_kill_cues with
             | Some cue -> Some ("mutant:" ^ cue)
             | None ->
                 if contains_ci body "escape" && has_test_subject body then
                   Some "mutant:escape"
                 else None
           else None)

let find_vacuous_signal scope =
  List.find_map find_vacuous_signal_in_item (split_finding_items scope)

type section_kind = Findings | Other

(* Canonical Brief.verdict_shape_for section headers, ordered longest-first
   so "not checked:" always matches before "checked:". *)
let verdict_section_headers = [
  ("not checked:", Other);
  ("follow-ups:", Other);
  ("mechanical:", Other);
  ("findings:", Findings);
  ("rule_ids:", Other);
  ("verdict:", Other);
  ("checked:", Other);
  ("gate:", Other);
]

let ends_with_severity_tag lower k =
  let check tag =
    let tlen = String.length tag in
    k >= tlen && String.sub lower (k - tlen) tlen = tag in
  check "[critical]" || check "[major]" || check "[minor]"

let is_header_boundary s lower i =
  let rec skip_hws j =
    if j > 0 && (s.[j - 1] = ' ' || s.[j - 1] = '\t') then skip_hws (j - 1)
    else j in
  let k = skip_hws i in
  k = 0 || match s.[k - 1] with
    | '\n' | '\r' | ';' | '|' -> true
    | ']' -> not (ends_with_severity_tag lower k)
    | _ -> false

let is_all_caps_slice s i len =
  let rec go j =
    if j >= i + len then true
    else
      let c = s.[j] in
      if c >= 'a' && c <= 'z' then false else go (j + 1) in
  go i

(* Extract negative FINDINGS text from structured grader verdict reasons.
   - If FINDINGS: header(s) appear, join only their spans (excluding CHECKED:,
     NOT CHECKED:, FOLLOW-UPS:, VERDICT:, MECHANICAL:, RULE_IDS:, GATE:).
   - If only non-FINDINGS headers appear, take the leading preamble before the
     first header so passing CHECKED receipts are excluded.
   - If zero canonical headers appear, return the raw reason unchanged to
     preserve legacy unsectioned --reason detection. *)
let extract_findings_text reason =
  let n = String.length reason in
  let lower = String.lowercase_ascii reason in
  let rec scan i acc =
    if i >= n then List.rev acc
    else if i > 0 && is_ascii_word_char reason.[i - 1] then scan (i + 1) acc
    else
      let matched =
        List.find_opt (fun (hdr, _) ->
            let hlen = String.length hdr in
            matches_at lower i hdr
            && (is_header_boundary reason lower i || is_all_caps_slice reason i hlen))
          verdict_section_headers in
      match matched with
      | Some (hdr, kind) ->
          let end_pos = i + String.length hdr in
          scan end_pos ((i, end_pos, kind) :: acc)
      | None -> scan (i + 1) acc in
  match scan 0 [] with
  | [] -> reason
  | (first_pos, _, _) :: _ as spans ->
      let rec collect acc = function
        | [] -> List.rev acc
        | [ (_, body_start, Findings) ] ->
            List.rev (String.sub reason body_start (n - body_start) :: acc)
        | (_, body_start, Findings) :: ((next_pos, _, _) :: _ as rest) ->
            collect (String.sub reason body_start (next_pos - body_start) :: acc) rest
        | _ :: rest -> collect acc rest in
      (match collect [] spans with
       | [] -> String.sub reason 0 first_pos
       | parts -> String.concat "\n" parts)

let plug_vacuous_test_bounce ev =
  List.concat_map (fun qe ->
      List.concat_map (fun ne ->
          List.filter_map (fun (c, e) ->
              if e.le_verdict = "needs_fix" then
                let scope = extract_findings_text e.le_reason in
                match find_vacuous_signal scope with
                | Some term ->
                    Some { rule = "vacuous_test_bounce"; layer = Git; severity = Major;
                           quest = qe.qe_quest; node = ne.ne_node; cycle = c;
                           observed = Printf.sprintf "matched %S" term;
                           threshold = "vacuous/mutant test bounce";
                           evidence_ref = Printf.sprintf "ledger:%s:c%d" ne.ne_node c;
                           summary = Printf.sprintf "cycle %d bounced for weak/vacuous test (%s)" c term }
                | None -> None
              else None) (grade_entries_with_cycle ne.ne_entries)) qe.qe_nodes) ev.ev_quests

(* 5. grade_inversion: per-cycle sum(grade.active_s else grade.wall_s) > 180s &&
      > 1.5x per-cycle sum(author.active_s when >0 else author.wall_s),
      or sum(grade.tokens_out) > 25k * n_roles && > 1.5 * n_roles * sum(author.tokens_out)
      when both > 0 (where n_roles prefers persisted grade.roles samples, falling
      back to configured quest.json lane role count, else 1). *)
let fmt_mult x =
  if Float.is_integer x then Printf.sprintf "%.0fx" x
  else Printf.sprintf "%.1fx" x

(* Ticket #53: bounded 1.5x token-branch multiplier for deletion-heavy cutover
   nodes (dels >= 500 && dels > 2 * max 1 adds). Leaves time branch, ordinary
   edits, and missing-stats (None) behavior unchanged. *)
let cutover_tok_mult = function
  | Some (adds, dels) when dels >= 500 && dels > 2 * max 1 adds -> 1.5
  | _ -> 1.0

let tok_inverted ~diff_churn ~grade_out ~author_out ~n_roles =
  let role_mult = float_of_int (max 1 n_roles) in
  let cut_mult = cutover_tok_mult diff_churn in
  grade_out > 25_000. *. role_mult *. cut_mult
  && author_out > 0.
  && grade_out > author_out *. (1.5 *. role_mult *. cut_mult)

(* Ticket #61: exempt lane=micro nodes whose handed-off commits touched zero
   code files (strictly docs/skills/non-code). Standard/high-blast-radius,
   unknown (None), or any code-touching micro node stays strictly enforced. *)
let is_micro_zero_code (ne : node_evidence) =
  match ne.ne_lane, ne.ne_code_files with
  | Some lane, Some 0 ->
      String.lowercase_ascii (String.trim lane) = "micro"
  | _ -> false

let paired_cycle_metrics (samples : Metrics.sample list) (cycles : int list) :
    (int * float * float) list * (int * float * float) list =
  let uniq_cycles = List.sort_uniq Int.compare cycles in
  let t_pairs =
    List.filter_map (fun c ->
        match cycle_time_for ~prefix:"grade" ~require_positive_active:false ~cycle:c samples,
              cycle_time_for ~prefix:"author" ~require_positive_active:true ~cycle:c samples with
        | Some (g, _), Some (a, _) when g > 0. && a > 0. -> Some (c, g, a)
        | _ -> None) uniq_cycles in
  let k_pairs =
    List.filter_map (fun c ->
        let g = sum_cycle_metric ~cycle:c "grade.tokens_out" samples in
        let a = sum_cycle_metric ~cycle:c "author.tokens_out" samples in
        if g > 0. && a > 0. then Some (c, g, a) else None) uniq_cycles in
  (t_pairs, k_pairs)

let plug_grade_inversion ev =
  List.concat_map (fun qe ->
      List.filter_map (fun ne ->
          if is_micro_zero_code ne then None
          else
          let all_cycles =
            ne.ne_samples
            |> List.map (fun (s : Metrics.sample) -> s.cycle)
            |> List.sort_uniq Int.compare in
          let (t_pairs, k_pairs) = paired_cycle_metrics ne.ne_samples all_cycles in
          let total_t =
            all_cycles
            |> List.filter (fun c ->
                   match cycle_time_for ~prefix:"grade" ~require_positive_active:false ~cycle:c ne.ne_samples with
                   | Some (g, _) when g > 0. -> true
                   | _ -> false)
            |> List.length
            |> max (List.length t_pairs) in
          let total_k =
            all_cycles
            |> List.filter (fun c -> sum_cycle_metric ~cycle:c "grade.tokens_out" ne.ne_samples > 0.)
            |> List.length
            |> max (List.length k_pairs) in
          let gt = List.fold_left (fun acc (_, g, _) -> acc +. g) 0. t_pairs in
          let at = List.fold_left (fun acc (_, _, a) -> acc +. a) 0. t_pairs in
          let go = List.fold_left (fun acc (_, g, _) -> acc +. g) 0. k_pairs in
          let ao = List.fold_left (fun acc (_, _, a) -> acc +. a) 0. k_pairs in
          let paired_k_cycles = List.map (fun (c, _, _) -> c) k_pairs in
          let n_roles =
            let paired_samples =
              List.filter (fun (s : Metrics.sample) -> List.mem s.cycle paired_k_cycles) ne.ne_samples in
            match max_roles_in_samples paired_samples with
            | Some n -> n
            | None -> node_role_count ~graders:ev.ev_execution_graders qe ne.ne_node in
          let role_mult = float_of_int n_roles in
          let cut_mult = cutover_tok_mult ne.ne_diff_churn in
          let tok_mult = 1.5 *. role_mult *. cut_mult in
          let time_inv = t_pairs <> [] && gt > 180. && at > 0. && gt > 1.5 *. at in
          let tok_inv =
            k_pairs <> []
            && tok_inverted ~diff_churn:ne.ne_diff_churn ~grade_out:go ~author_out:ao ~n_roles in
          if time_inv then
            let paired_t_cycles = List.map (fun (c, _, _) -> c) t_pairs in
            let g_kind = kind_of_paired ~prefix:"grade" ~require_positive_active:false paired_t_cycles ne.ne_samples in
            let a_kind = kind_of_paired ~prefix:"author" ~require_positive_active:true paired_t_cycles ne.ne_samples in
            let ratio = gt /. at in
            let n_t = List.length t_pairs in
            let observed =
              if n_t < total_t then
                Printf.sprintf "grade %.0fs vs author %.0fs (%.2fx; %d/%d cycles)" gt at ratio n_t total_t
              else
                Printf.sprintf "grade %.0fs vs author %.0fs (%.2fx)" gt at ratio in
            Some { rule = "grade_inversion"; layer = Git; severity = Major;
                   quest = qe.qe_quest; node = ne.ne_node; cycle = 0;
                   observed;
                   threshold = "> 180s & > 1.5x author";
                   evidence_ref = Printf.sprintf "metrics:%s" ne.ne_node;
                   summary = Printf.sprintf "grading %s (%.0fs) exceeded 1.5x author %s (%.0fs) across %d/%d paired cycles"
                               (time_label g_kind) gt (time_label a_kind) at n_t total_t }
          else if tok_inv then
            let mult_s = fmt_mult tok_mult in
            let floor_k = 25. *. role_mult *. cut_mult in
            let floor_s =
              if Float.is_integer floor_k then Printf.sprintf "%.0fk" floor_k
              else Printf.sprintf "%.1fk" floor_k in
            let cut_tag = if cut_mult > 1.0 then " [cutover-weighted]" else "" in
            let threshold =
              if n_roles > 1 then
                Printf.sprintf "> %s & grade.tokens_out > %s author (%d roles)%s"
                  floor_s mult_s n_roles cut_tag
              else Printf.sprintf "> %s & grade.tokens_out > %s author%s" floor_s mult_s cut_tag in
            let n_k = List.length k_pairs in
            let observed =
              if n_k < total_k then
                Printf.sprintf "grade %.0f vs author %.0f tok_out (%d/%d cycles)" go ao n_k total_k
              else
                Printf.sprintf "grade %.0f vs author %.0f tok_out" go ao in
            Some { rule = "grade_inversion"; layer = Git; severity = Major;
                   quest = qe.qe_quest; node = ne.ne_node; cycle = 0;
                   observed;
                   threshold;
                   evidence_ref = Printf.sprintf "metrics:%s" ne.ne_node;
                   summary = Printf.sprintf "grader output tokens (%.0f) exceeded %s author output tokens (%.0f) across %d/%d paired cycles"
                     go mult_s ao n_k total_k }
          else None) qe.qe_nodes) ev.ev_quests

(* 6. coverage_gap: grade/handoff edges > 0 with 0 samples; skips legacy pre-metrics quests *)
let metrics_era_cutoff = "2026-11-21T00:00:00Z"

let is_legacy_pre_metrics qe =
  let any_samples = List.exists (fun ne -> ne.ne_samples <> []) qe.qe_nodes in
  if any_samples then false
  else
    let latest_ts = List.fold_left (fun acc ne ->
        List.fold_left (fun a e -> if e.le_ts > a then e.le_ts else a) acc ne.ne_entries) "" qe.qe_nodes in
    latest_ts <> "" && latest_ts < metrics_era_cutoff

let plug_coverage_gap ev =
  List.concat_map (fun qe ->
      if is_legacy_pre_metrics qe then []
      else
        List.concat_map (fun ne ->
            let non_refused = List.filter (fun e -> not e.le_refused) ne.ne_entries in
            let n_grades = List.length (List.filter (fun e -> e.le_edge = "grade") non_refused) in
            let n_handoffs = List.length (List.filter (fun e -> e.le_edge = "handoff") non_refused) in
            let has_grade_sample = List.exists (fun (s : Metrics.sample) ->
                String.starts_with ~prefix:"grade." s.metric) ne.ne_samples in
            let has_author_sample = List.exists (fun (s : Metrics.sample) ->
                String.starts_with ~prefix:"author." s.metric) ne.ne_samples in
            let miss_g = n_grades > 0 && not has_grade_sample in
            let miss_a = n_handoffs > 0 && not has_author_sample in
            let base =
              if miss_g || miss_a then
                let parts =
                  (if miss_g then [ Printf.sprintf "0/%d grades" n_grades ] else [])
                  @ (if miss_a then [ Printf.sprintf "0/%d handoffs" n_handoffs ] else []) in
                let obs = String.concat ", " parts ^ " measured" in
                [ { rule = "coverage_gap"; layer = Git; severity = Minor;
                    quest = qe.qe_quest; node = ne.ne_node; cycle = 0;
                    observed = obs;
                    threshold = "> 0 samples per grade/handoff";
                    evidence_ref = Printf.sprintf "metrics:%s" ne.ne_node;
                    summary = Printf.sprintf "metrics missing for node (%s)" obs } ]
              else [] in
            let partial =
              partial_grade_roles ~graders:ev.ev_execution_graders qe ne
              |> List.map (fun (cycle, measured, missing) ->
                     let exp_n = List.length measured + List.length missing in
                     let meas_n = List.length measured in
                     let miss_str = String.concat ", " missing in
                     let obs =
                       Printf.sprintf "%d/%d roles measured (missing: %s)" meas_n exp_n miss_str in
                     { rule = "coverage_gap"; layer = Git; severity = Minor;
                       quest = qe.qe_quest; node = ne.ne_node; cycle;
                       observed = obs;
                       threshold = "all expected specialist roles measured";
                       evidence_ref = Printf.sprintf "metrics:%s:c%d" ne.ne_node cycle;
                       summary =
                         Printf.sprintf "partial specialist grade coverage on cycle %d (%s)" cycle obs }) in
            base @ partial) qe.qe_nodes) ev.ev_quests

(* 7. desk_leak: unreleased grade-* desk for landed/deleted node, or >=3 identical E_* refusals *)
let plug_desk_leak ev =
  List.concat_map (fun qe ->
      let state_of = Hashtbl.create 8 in
      List.iter (fun ne -> Hashtbl.replace state_of ne.ne_node ne.ne_state) qe.qe_nodes;
      let all_terminal = qe.qe_nodes <> [] && List.for_all (fun ne ->
          ne.ne_state = "landed" || ne.ne_state = "deleted") qe.qe_nodes in
      let desk_findings = List.filter_map (fun d ->
          if d.di_missing then None
          else if String.starts_with ~prefix:"grade-" d.di_run_id then
            let node_done = match Hashtbl.find_opt state_of d.di_node with
              | Some ("landed" | "deleted") -> true
              | _ -> all_terminal in
            if node_done then
              Some { rule = "desk_leak"; layer = Git; severity = Minor;
                     quest = qe.qe_quest; node = d.di_node; cycle = 0;
                     observed = d.di_run_id;
                     threshold = "0 unreleased grade desks";
                     evidence_ref = "desk:" ^ d.di_path;
                     summary = Printf.sprintf "grade desk %s still open after node landed" d.di_run_id }
            else None
          else None) qe.qe_open_desks in
      let refusal_findings = List.concat_map (fun ne ->
          let counts = Hashtbl.create 4 in
          List.iter (fun e ->
              if e.le_refused && e.le_error_code <> "" then
                let prev = Option.value (Hashtbl.find_opt counts e.le_error_code) ~default:0 in
                Hashtbl.replace counts e.le_error_code (prev + 1)) ne.ne_entries;
          Hashtbl.fold (fun code n acc ->
              if n >= 3 then
                { rule = "desk_leak"; layer = Git; severity = Minor;
                  quest = qe.qe_quest; node = ne.ne_node; cycle = 0;
                  observed = Printf.sprintf "%dx %s" n code;
                  threshold = ">= 3 identical E_* refusals";
                  evidence_ref = Printf.sprintf "ledger:%s:%s" ne.ne_node code;
                  summary = Printf.sprintf "repeated %s refusal (%dx) in ledger" code n } :: acc
              else acc) counts []) qe.qe_nodes in
      desk_findings @ refusal_findings) ev.ev_quests

(* 8. post_land_commits (Tickets #37, #90, #101): split non-status commits after
   the last commit-bearing code node into:
   - human_gate_fix (Minor): committed <= trailing_gate_fin_ts while a trailing
     planned human-gate / human-actor node was still open before goal_fin.
   - post_land_test_coverage (Minor): unexempt post-goal_fin test-only commits
     that are either strictly additive (d = 0, a > 0) or hunk-verified
     net-additive assertion strengthening (d > 0 with plc_patch = Some p).
   - post_land_bugfix (Major): all remaining unexempt post-goal_fin commits
     (production edits, mixed diffs, test weakening, non-expanding edits,
     binary diffs, or missing patch evidence). *)
let is_planned_gate_kind = function
  | "human-gate" | "human-actor" -> true
  | _ -> false

let max_float_opt a b =
  match a, b with
  | None, x | x, None -> x
  | Some x, Some y -> Some (Float.max x y)

let trailing_gate_fin_ts (nodes : node_evidence list) =
  let all_terminal =
    nodes <> []
    && List.for_all (fun ne -> ne.ne_state = "landed" || ne.ne_state = "deleted") nodes in
  if not all_terminal then None
  else
    let (code_ts, gate_ts) =
      List.fold_left (fun (acc_code, acc_gate) ne ->
          if ne.ne_state <> "landed" then (acc_code, acc_gate)
          else if is_planned_gate_kind ne.ne_kind then
            let g_ts =
              List.fold_left (fun best e ->
                  if (not e.le_refused) && e.le_edge = "approve" && e.le_to = "landed" then
                    max_float_opt best (Tx.seconds e.le_ts)
                  else best) acc_gate ne.ne_entries in
            (acc_code, g_ts)
          else
            let (_, c_ts) =
              List.fold_left (fun (last_c, best) e ->
                  if e.le_refused then (last_c, best)
                  else
                    let lc =
                      match e.le_commit with
                      | Some c when c <> "" -> Some c
                      | _ -> last_c in
                    let best' =
                      if (e.le_edge = "land" || e.le_to = "landed") && lc <> None then
                        max_float_opt best (Tx.seconds e.le_ts)
                      else best in
                    (lc, best')) (None, acc_code) ne.ne_entries in
            (c_ts, acc_gate))
        (None, None) nodes in
    match code_ts, gate_ts with
    | Some ct, Some gt when gt >= ct -> Some gt
    | None, Some gt -> Some gt
    | _ -> None

let classify_post_land_commits (nodes : node_evidence list) (commits : post_land_commit list) =
  match trailing_gate_fin_ts nodes with
  | None -> ([], commits)
  | Some gate_ts ->
      List.partition (fun (c : post_land_commit) ->
          match c.plc_ts with
          | Some ct -> ct <= gate_ts
          | None -> false) commits

let mk_commit_finding ~rule ~severity ~threshold ~summary_prefix ~quest = function
  | [] -> None
  | first :: _ as cs ->
      let n = List.length cs in
      let sha = short_sha first.plc_sha in
      Some { rule; layer = Git; severity;
             quest; node = ""; cycle = 0;
             observed = Printf.sprintf "%d commits" n;
             threshold;
             evidence_ref = "git:" ^ sha;
             summary = Printf.sprintf "%d %s (e.g. %s: %s)" n summary_prefix sha first.plc_subject }

let is_applied_sha applied_shas full_sha =
  let sha_lc = String.lowercase_ascii (String.trim full_sha) in
  sha_lc <> ""
  && List.exists (fun pref -> String.starts_with ~prefix:pref sha_lc) applied_shas

let applied_shas_for_quest ev quest =
  ev.ev_feedback_records
  |> List.filter (fun fb -> fb.fb_quest = quest)
  |> List.concat_map (fun fb -> fb.fb_applied_shas)
  |> List.sort_uniq String.compare

let is_test_path raw_path =
  let p = String.trim raw_path in
  if p = "" then false
  else
    let lower = String.lowercase_ascii p in
    let base = Filename.basename lower in
    let is_rejected_file =
      String.starts_with ~prefix:"scripts/" lower
      || base = "dune"
      || base = "dune-project"
      || List.exists (fun suf -> Filename.check_suffix base suf)
           [ ".tsv"; ".json"; ".yaml"; ".yml"; ".toml"; ".lock"; ".md" ] in
    if is_rejected_file then false
    else
      let in_test_dir =
        String.starts_with ~prefix:"test/" lower
        || String.starts_with ~prefix:"tests/" lower
        || Tx.contains lower "/test/"
        || Tx.contains lower "/tests/" in
      let has_ext =
        base <> "" && base.[0] <> '.'
        &&
        match String.rindex_opt base '.' with
        | Some i -> i > 0 && i + 1 < String.length base
        | None -> false in
      let has_test_basename =
        (String.starts_with ~prefix:"test_" base && Filename.check_suffix base ".ml")
        || (has_ext
            && (Tx.contains base "_test."
                || Tx.contains base ".test."
                || Tx.contains base "_spec.")) in
      in_test_dir || has_test_basename

type diff_hunk = {
  h_removed : string list;
  h_added : string list;
}

type ocaml_tok =
  | Ident of string
  | Str of string
  | Char of string
  | Sym of string

let is_ocaml_path raw_path =
  let lower = String.lowercase_ascii (String.trim raw_path) in
  Filename.check_suffix lower ".ml" || Filename.check_suffix lower ".mli"

let diff_git_header_path ln =
  let prefix = "diff --git " in
  let plen = String.length prefix in
  if not (String.starts_with ~prefix ln) then None
  else
    let rest = String.sub ln plen (String.length ln - plen) in
    let len = String.length rest in
    if String.starts_with ~prefix:"a/" rest && len >= 7 && (len - 5) mod 2 = 0 then
      let n = (len - 5) / 2 in
      let a_path = String.sub rest 2 n in
      let sep = String.sub rest (2 + n) 3 in
      let b_path = String.sub rest (5 + n) n in
      if sep = " b/" && a_path = b_path && a_path <> "" then Some a_path else None
    else None

let parse_u0_hunks (patch : string) : (string * diff_hunk list) list option =
  let lines = String.split_on_char '\n' patch in
  let flush_hunk cur_opt hunks_rev =
    match cur_opt with
    | None -> hunks_rev
    | Some (rem_rev, add_rev) ->
        { h_removed = List.rev rem_rev; h_added = List.rev add_rev } :: hunks_rev in
  let flush_file path_opt hunks_rev cur_opt files_rev =
    match path_opt with
    | None -> Ok files_rev
    | Some p ->
        let hunks = List.rev (flush_hunk cur_opt hunks_rev) in
        if p = "" || hunks = [] then Error ()
        else if List.exists (fun (ep, _) -> ep = p) files_rev then Error ()
        else Ok ((p, hunks) :: files_rev) in
  let rec go in_hunk cur_path hunks_rev cur_hunk files_rev = function
    | [] ->
        (match flush_file cur_path hunks_rev cur_hunk files_rev with
         | Error () -> None
         | Ok [] -> None
         | Ok fs -> Some (List.rev fs))
    | raw_ln :: rest ->
        let n = String.length raw_ln in
        let ln =
          if n > 0 && raw_ln.[n - 1] = '\r' then String.sub raw_ln 0 (n - 1)
          else raw_ln in
        if String.starts_with ~prefix:"Binary files " ln
           || String.starts_with ~prefix:"GIT binary patch" ln then None
        else if String.starts_with ~prefix:"diff --git " ln then
          (match flush_file cur_path hunks_rev cur_hunk files_rev with
           | Error () -> None
           | Ok files_rev' ->
               go false (diff_git_header_path ln) [] None files_rev' rest)
        else if (not in_hunk) && String.starts_with ~prefix:"+++ b/" ln then
          let p = String.sub ln 6 (String.length ln - 6) in
          go false (Some p) hunks_rev cur_hunk files_rev rest
        else if (not in_hunk) && String.starts_with ~prefix:"--- a/" ln && cur_path = None then
          let p = String.sub ln 6 (String.length ln - 6) in
          go false (Some p) hunks_rev cur_hunk files_rev rest
        else if String.starts_with ~prefix:"@@ " ln then
          if cur_path = None then None
          else go true cur_path (flush_hunk cur_hunk hunks_rev) (Some ([], [])) files_rev rest
        else if in_hunk && ln <> "\\ No newline at end of file" then
          (match cur_hunk with
           | Some (rem_rev, add_rev) when String.starts_with ~prefix:"-" ln ->
               let body = String.sub ln 1 (String.length ln - 1) in
               go in_hunk cur_path hunks_rev (Some (body :: rem_rev, add_rev)) files_rev rest
           | Some (rem_rev, add_rev) when String.starts_with ~prefix:"+" ln ->
               let body = String.sub ln 1 (String.length ln - 1) in
               go in_hunk cur_path hunks_rev (Some (rem_rev, body :: add_rev)) files_rev rest
           | _ -> go in_hunk cur_path hunks_rev cur_hunk files_rev rest)
        else
          go in_hunk cur_path hunks_rev cur_hunk files_rev rest in
  go false None [] None [] lines

(* Pure OCaml stdlib lexical normalizer (Ticket #111): strips whitespace and
   balanced nested (* ... *) comments while preserving string literals verbatim
   and lexing polymorphic type variables ('a) cleanly without misreading them
   as character literals. Fails closed (None) on unterminated comments/strings
   or stray comment closers. *)
let ocaml_code_tokens (src : string) : ocaml_tok list option =
  let n = String.length src in
  let is_ws = function ' ' | '\t' | '\r' | '\n' -> true | _ -> false in
  let is_digit = function '0' .. '9' -> true | _ -> false in
  let is_oct = function '0' .. '7' -> true | _ -> false in
  let is_hex = function '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' -> true | _ -> false in
  let is_ident_start = function 'a' .. 'z' | 'A' .. 'Z' | '_' -> true | _ -> false in
  let is_ident_cont = function 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '\'' -> true | _ -> false in
  let is_qstr_id = function 'a' .. 'z' | '_' -> true | _ -> false in
  let match_qstr_open i =
    if i >= n || src.[i] <> '{' then None
    else
      let rec scan j =
        if j >= n then None
        else if src.[j] = '|' then Some (String.sub src (i + 1) (j - i - 1), j + 1)
        else if is_qstr_id src.[j] then scan (j + 1)
        else None in
      scan (i + 1) in
  let scan_qstr id start =
    let closer = "|" ^ id ^ "}" in
    let clen = String.length closer in
    match Tx.find_from src start closer with
    | None -> None
    | Some k -> Some (String.sub src start (k - start), k + clen) in
  let scan_dstr start =
    let rec go i =
      if i >= n then None
      else if src.[i] = '\\' then
        if i + 1 < n then go (i + 2) else None
      else if src.[i] = '"' then Some (String.sub src start (i - start), i + 1)
      else go (i + 1) in
    go start in
  let match_char_lit i =
    if i + 2 >= n || src.[i] <> '\'' then None
    else if src.[i + 1] = '\\' then
      if i + 3 < n && src.[i + 3] = '\''
         && (match src.[i + 2] with 'n' | 't' | 'r' | 'b' | '\\' | '\'' | '"' | ' ' -> true | _ -> false)
      then Some (i + 4)
      else if i + 5 < n && is_digit src.[i + 2] && is_digit src.[i + 3] && is_digit src.[i + 4] && src.[i + 5] = '\''
      then Some (i + 6)
      else if i + 5 < n && src.[i + 2] = 'x' && is_hex src.[i + 3] && is_hex src.[i + 4] && src.[i + 5] = '\''
      then Some (i + 6)
      else if i + 6 < n && src.[i + 2] = 'o' && is_oct src.[i + 3] && is_oct src.[i + 4] && is_oct src.[i + 5] && src.[i + 6] = '\''
      then Some (i + 7)
      else None
    else if src.[i + 1] <> '\'' && src.[i + 1] <> '\n' && src.[i + 2] = '\'' then
      Some (i + 3)
    else None in
  let skip_comment start =
    let rec go i depth =
      if depth = 0 then Some i
      else if i >= n then None
      else if i + 1 < n && src.[i] = '(' && src.[i + 1] = '*' then
        go (i + 2) (depth + 1)
      else if i + 1 < n && src.[i] = '*' && src.[i + 1] = ')' then
        go (i + 2) (depth - 1)
      else if src.[i] = '\'' then
        (match match_char_lit i with
         | Some next_i -> go next_i depth
         | None -> go (i + 1) depth)
      else if src.[i] = '"' then
        (match scan_dstr (i + 1) with
         | Some (_, next_i) -> go next_i depth
         | None -> None)
      else if src.[i] = '{' then
        (match match_qstr_open i with
         | Some (id, body_start) ->
             (match scan_qstr id body_start with
              | Some (_, next_i) -> go next_i depth
              | None -> None)
         | None -> go (i + 1) depth)
      else go (i + 1) depth in
    go start 1 in
  let rec lex i acc =
    if i >= n then Some (List.rev acc)
    else if is_ws src.[i] then lex (i + 1) acc
    else if i + 1 < n && src.[i] = '(' && src.[i + 1] = '*' then
      (match skip_comment (i + 2) with
       | Some next_i -> lex next_i acc
       | None -> None)
    else if i + 1 < n && src.[i] = '*' && src.[i + 1] = ')' then
      None
    else if src.[i] = '"' then
      (match scan_dstr (i + 1) with
       | Some (s, next_i) -> lex next_i (Str s :: acc)
       | None -> None)
    else if src.[i] = '{' then
      (match match_qstr_open i with
       | Some (id, body_start) ->
           (match scan_qstr id body_start with
            | Some (s, next_i) -> lex next_i (Str s :: acc)
            | None -> None)
       | None -> lex (i + 1) (Sym "{" :: acc))
    else if src.[i] = '\'' then
      (match match_char_lit i with
       | Some next_i -> lex next_i (Char (String.sub src i (next_i - i)) :: acc)
       | None -> lex (i + 1) (Sym "'" :: acc))
    else if is_ident_start src.[i] then
      let rec stop j = if j < n && is_ident_cont src.[j] then stop (j + 1) else j in
      let j = stop (i + 1) in
      lex j (Ident (String.sub src i (j - i)) :: acc)
    else if is_digit src.[i] then
      let rec stop j =
        if j < n && (is_ident_cont src.[j] || src.[j] = '.') then stop (j + 1) else j in
      let j = stop (i + 1) in
      lex j (Ident (String.sub src i (j - i)) :: acc)
    else
      lex (i + 1) (Sym (String.make 1 src.[i]) :: acc) in
  lex 0 []

let is_comment_only_ocaml_hunks (hunks : diff_hunk list) : bool =
  hunks <> []
  && List.for_all (fun (h : diff_hunk) ->
         match ocaml_code_tokens (String.concat "\n" h.h_removed),
               ocaml_code_tokens (String.concat "\n" h.h_added) with
         | Some rt, Some at -> rt = at
         | _ -> false) hunks

(* Strip balanced OCaml (* ... *) and C/JS /* ... */ block comments across lines
   while respecting double-quoted strings, then drop blank or line-comment-only
   ('#', '//') lines so comment padding cannot masquerade as code. *)
let strip_block_comments_line (ocaml_d, c_in) line =
  let n = String.length line in
  let buf = Buffer.create n in
  let rec go i od ci in_str esc =
    if i >= n then (od, ci, Buffer.contents buf)
    else if in_str then
      let ch = line.[i] in
      Buffer.add_char buf ch;
      if esc then go (i + 1) od ci true false
      else if ch = '\\' then go (i + 1) od ci true true
      else if ch = '"' then go (i + 1) od ci false false
      else go (i + 1) od ci true false
    else if od > 0 then
      if i + 1 < n && line.[i] = '(' && line.[i + 1] = '*' then
        go (i + 2) (od + 1) ci false false
      else if i + 1 < n && line.[i] = '*' && line.[i + 1] = ')' then
        go (i + 2) (od - 1) ci false false
      else
        go (i + 1) od ci false false
    else if ci then
      if i + 1 < n && line.[i] = '*' && line.[i + 1] = '/' then
        go (i + 2) od false false false
      else
        go (i + 1) od true false false
    else if i + 1 < n && line.[i] = '(' && line.[i + 1] = '*' then
      go (i + 2) 1 ci false false
    else if i + 1 < n && line.[i] = '/' && line.[i + 1] = '*' then
      go (i + 2) od true false false
    else if line.[i] = '"' then begin
      Buffer.add_char buf '"';
      go (i + 1) od ci true false
    end else begin
      Buffer.add_char buf line.[i];
      go (i + 1) od ci false false
    end in
  go 0 ocaml_d c_in false false

let filter_code_lines lines =
  let rec go state acc = function
    | [] -> List.rev acc
    | line :: rest ->
        let (od, ci, stripped) = strip_block_comments_line state line in
        let t = String.trim stripped in
        let is_comment =
          t = ""
          || String.starts_with ~prefix:"#" t
          || String.starts_with ~prefix:"//" t
          || t = "*)" || t = "*/" in
        go (od, ci) (if is_comment then acc else t :: acc) rest in
  go (0, false) [] lines

let weakening_substrings = [
  ".skip("; "test.skip"; "it.skip"; "describe.skip";
  "xit("; "xdescribe("; "xtest(";
  "pytest.mark.skip"; "@unittest.skip"; "unittest.skip";
  "t.skip("; "t.skipnow(";
  "let _ = ()";
  "expect(true).tobe(true)"; "expect(true).toequal(true)";
  "assert(true)"; "assert (true)";
]

let has_weakening_marker raw_line =
  let t = String.lowercase_ascii (String.trim raw_line) in
  List.exists (Tx.contains t) weakening_substrings
  || Tx.has_word t "skip_if"
  || t = "pass"
  || String.starts_with ~prefix:"pass " t
  || String.starts_with ~prefix:"pass#" t
  || String.starts_with ~prefix:"pass;" t
  || t = "assert true"
  || String.starts_with ~prefix:"assert true;" t
  || (Tx.contains t "assert_bool" && Tx.has_word t "true")

let assertion_tokens = [
  "assert_"; "qcheck2.test.make"; "assert "; "assert."; "assert(";
  "expect("; "expect_eq"; "expect "; "self.assert"; "pytest.raises";
  "alcotest.check";
]

let is_assertion_line line =
  let l = String.lowercase_ascii (String.trim line) in
  List.exists (Tx.contains l) assertion_tokens

let count_assertions lines =
  List.length (List.filter is_assertion_line lines)

let non_ws_chars lines =
  List.fold_left (fun acc s ->
      let n = String.length s in
      let rec count i c =
        if i >= n then c
        else
          match s.[i] with
          | ' ' | '\t' | '\r' | '\n' -> count (i + 1) c
          | _ -> count (i + 1) (c + 1) in
      acc + count 0 0) 0 lines

(* With -U0, lifting a local case table out of a test splits one
   refactor into an insertion and a shrinking replacement. Require the
   same loop over the lifted table and new assertions using that table;
   an unrelated assertion must never offset a deleted check. *)
let shared_case_table hunks =
  let declaration = Str.regexp {|^const +\([a-zA-Z_$][a-zA-Z0-9_$]*\) *= *\[$|} in
  let table = function
    | decl :: rows when Str.string_match declaration decl 0 ->
        let name = Str.matched_group 1 decl in
        (match List.rev rows with
         | "];" :: (_ :: _ as data) -> Some (name, data)
         | _ -> None)
    | _ -> None in
  let added, edits = List.partition (fun h -> h.h_removed = []) hunks in
  let additions = List.map (fun h -> h.h_added) added in
  let uses name line = String.starts_with ~prefix:"for (" line && Tx.contains line (" of " ^ name ^ ")") in
  (* Keep row order and structure. A string literal may be extended
     in place (e.g. "miss" -> "missed"), but cases can't disappear. *)
  let preserves_row before after =
    let rec compare_parts literal xs ys =
      match xs, ys with
      | [], [] -> true
      | x :: xs, y :: ys ->
          (x = y || (literal && x <> "" && String.starts_with ~prefix:x y))
          && compare_parts (not literal) xs ys
      | _ -> false in
    compare_parts false (String.split_on_char '"' before) (String.split_on_char '"' after) in
  let lifted old_name rows loop replacement lines =
    match table lines with
    | Some (name, moved) ->
        let rename = Str.regexp_string (" of " ^ old_name ^ ")") in
        uses old_name loop && Str.replace_first rename (" of " ^ name ^ ")") loop = replacement
        && List.length moved = List.length rows
        && List.for_all2 preserves_row rows moved
        && List.exists (fun code -> List.exists (uses name) code && count_assertions code > 0) additions
    | None -> false in
  match edits with
  | [h] ->
      let removed = filter_code_lines h.h_removed in
      count_assertions removed = 0
      && (match List.rev removed, h.h_added with
          | loop :: rest, [replacement] ->
              (match table (List.rev rest) with
               | Some (name, rows) -> List.exists (lifted name rows loop replacement) additions
               | None -> false)
          | _ -> false)
  | _ -> false

let is_strengthening_test_file ~single_file (path, (hunks : diff_hunk list)) =
  hunks <> []
  && List.for_all (fun h -> not (List.exists has_weakening_marker h.h_added)) hunks
  &&
  let code =
    List.map (fun h -> { h_removed = filter_code_lines h.h_removed; h_added = filter_code_lines h.h_added }) hunks in
  if not (List.for_all (fun h -> h.h_added <> []) code) then false
  else
    let strict_strengthens h =
      match h.h_removed with
      | [] -> true
      | rem_code ->
          let add_code = h.h_added in
          let add_a = count_assertions add_code in
          let rem_a = count_assertions rem_code in
          List.length add_code > List.length rem_code
          && add_a >= rem_a
          && (add_a > rem_a || non_ws_chars add_code > non_ws_chars rem_code) in
    let ocaml_fixture_strengthens () =
      let all_add = List.concat_map (fun h -> h.h_added) code in
      let all_rem = List.concat_map (fun h -> h.h_removed) code in
      let file_grows =
        List.length all_add > List.length all_rem
        && non_ws_chars all_add > non_ws_chars all_rem in
      file_grows
      && List.for_all (fun h ->
             if count_assertions h.h_removed > 0 then strict_strengthens h
             else true) code in
    List.for_all strict_strengthens code
    || (is_ocaml_path path && ocaml_fixture_strengthens ())
    || (single_file && shared_case_table code)

let is_strengthening_test_files ~single_file (files : (string * diff_hunk list) list) =
  files <> []
  && List.for_all (is_strengthening_test_file ~single_file) files

let strip_cr_line s =
  let n = String.length s in
  if n > 0 && s.[n - 1] = '\r' then String.sub s 0 (n - 1) else s

let parse_num_line line =
  match String.index_opt line '\t' with
  | None -> None
  | Some i1 ->
      (match String.index_from_opt line (i1 + 1) '\t' with
       | None -> None
       | Some i2 ->
           let a_s = String.sub line 0 i1 in
           let d_s = String.sub line (i1 + 1) (i2 - i1 - 1) in
           let path = String.sub line (i2 + 1) (String.length line - i2 - 1) in
           if path = "" then None
           else if a_s = "-" && d_s = "-" then Some (path, None)
           else
             (match int_of_string_opt a_s, int_of_string_opt d_s with
              | Some a, Some d when a >= 0 && d >= 0 -> Some (path, Some (a, d))
              | _ -> None))

let parse_numstat_entries out =
  let lines =
    String.split_on_char '\n' out
    |> List.map strip_cr_line
    |> List.filter (fun l -> l <> "") in
  let rec loop acc = function
    | [] -> Some (List.rev acc)
    | x :: xs -> (match parse_num_line x with Some v -> loop (v :: acc) xs | None -> None) in
  loop [] lines

(* Parse combined `git diff-tree --no-commit-id --raw --numstat --no-renames -r`
   output into unified commit_file entries. Fails closed (None) on any malformed
   line, missing section, or path-set mismatch between --raw and --numstat. *)
let parse_raw_and_numstat out =
  let lines =
    String.split_on_char '\n' out
    |> List.map strip_cr_line
    |> List.filter (fun l -> l <> "") in
  let raw_lines, num_lines =
    List.partition (fun l -> String.length l > 0 && l.[0] = ':') lines in
  let parse_raw_line line =
    match String.index_opt line '\t' with
    | None -> None
    | Some tab ->
        let meta = String.sub line 1 (tab - 1) in
        let path = String.sub line (tab + 1) (String.length line - tab - 1) in
        if path = "" then None
        else
          match String.split_on_char ' ' meta |> List.filter (fun s -> s <> "") with
          | [ _old_mode; new_mode; _old_sha; _new_sha; status ]
            when String.length new_mode = 6 && String.length status >= 1 ->
              Some (path, status, new_mode)
          | _ -> None in
  let rec parse_all f acc = function
    | [] -> Some (List.rev acc)
    | x :: xs -> (match f x with Some v -> parse_all f (v :: acc) xs | None -> None) in
  match parse_all parse_raw_line [] raw_lines, parse_all parse_num_line [] num_lines with
  | Some (_ :: _ as raws), Some (_ :: _ as nums) when List.length raws = List.length nums ->
      let num_map = Hashtbl.of_seq (List.to_seq nums) in
      let raw_paths = List.map (fun (p, _, _) -> p) raws |> List.sort String.compare in
      let num_paths = List.map fst nums |> List.sort String.compare in
      if raw_paths <> num_paths || Hashtbl.length num_map <> List.length nums then None
      else
        Some (List.map (fun (cf_path, cf_status, cf_mode) ->
            { cf_path; cf_status; cf_mode; cf_churn = Hashtbl.find num_map cf_path }) raws)
  | _ -> None

let inert_receipt_suffixes = [
  ".cast"; ".txt"; ".log"; ".md"; ".json"; ".jsonl"; ".jsonl.gz"; ".gz";
  ".sha256"; ".csv"; ".tsv"; ".svg"; ".png"; ".jpg"; ".jpeg"; ".webp"; ".pdf";
]

let governance_basenames = [
  "quest.json"; "map.json"; "backpack.json"; "context.json"; "feedback.json";
  "log.json"; "agents.md"; "claude.md"; "makefile"; "dune"; "dune-project";
]

let has_safe_receipt_segments path =
  path <> "" && path.[0] <> '/' && not (String.contains path '\\')
  && List.for_all (fun seg -> seg <> "" && seg <> "." && seg <> "..")
       (String.split_on_char '/' path)

let is_receipt_path ~quest path =
  let q_prefix = Layout.quests_root ^ "/" ^ quest ^ "/receipts/" in
  (String.starts_with ~prefix:q_prefix path && String.length path > String.length q_prefix)
  || (String.starts_with ~prefix:"receipts/" path && String.length path > String.length "receipts/")

let is_inert_receipt_file path =
  let lower = String.lowercase_ascii path in
  let base = Filename.basename lower in
  not (List.mem base governance_basenames)
  && List.exists (Filename.check_suffix lower) inert_receipt_suffixes

(* Ticket #162: exempt strictly additive (A), regular non-executable (100644),
   allowlisted-suffix Stage A receipt commits; fail closed on any M/D/T/R,
   executable/symlink mode, script/governance file, or mixed commit. *)
let is_additive_inert_receipt_commit ~quest (c : post_land_commit) =
  match c.plc_files with
  | Some (_ :: _ as fs) ->
      List.for_all
        (fun (f : commit_file) ->
          f.cf_status = "A"
          && f.cf_mode = "100644"
          && has_safe_receipt_segments f.cf_path
          && is_receipt_path ~quest f.cf_path
          && is_inert_receipt_file f.cf_path)
        fs
  | _ -> false

let is_additive_test_only_commit (c : post_land_commit) =
  match c.plc_files with
  | Some (_ :: _ as fs) ->
      let strictly_additive =
        List.for_all
          (function
            | { cf_path = p; cf_churn = Some (a, 0); _ } -> is_test_path p && a > 0
            | _ -> false)
          fs in
      if strictly_additive then true
      else
        let has_test = List.exists (fun f -> is_test_path f.cf_path) fs in
        let stats_valid =
          List.for_all
            (function
              | { cf_path = p; cf_churn = Some (a, _); _ } when is_test_path p -> a > 0
              | { cf_churn = Some _; _ } -> true
              | { cf_churn = None; _ } -> false)
            fs in
        if not (has_test && stats_valid) then false
        else
          (match c.plc_patch with
           | None -> false
           | Some patch ->
               (match parse_u0_hunks patch with
                | None -> false
                | Some file_hunks ->
                    let file_paths = List.map (fun f -> f.cf_path) fs |> List.sort String.compare in
                    let patch_paths = List.map fst file_hunks |> List.sort String.compare in
                    if file_paths <> patch_paths then false
                    else
                      let test_files, prod_files =
                        List.partition (fun (p, _) -> is_test_path p) file_hunks in
                      test_files <> []
                      && List.for_all (fun (p, hunks) ->
                             is_ocaml_path p && is_comment_only_ocaml_hunks hunks) prod_files
                      && is_strengthening_test_files ~single_file:(List.length fs = 1) test_files))
  | _ -> false

let plug_post_land_commits ev =
  List.concat_map (fun qe ->
      let non_receipt_commits =
        List.filter (fun c -> not (is_additive_inert_receipt_commit ~quest:qe.qe_quest c))
          qe.qe_post_land_commits in
      let (gate_fixes, post_goal_fixes) =
        classify_post_land_commits qe.qe_nodes non_receipt_commits in
      let applied = applied_shas_for_quest ev qe.qe_quest in
      let unexempt_post =
        List.filter (fun c -> not (is_applied_sha applied c.plc_sha)) post_goal_fixes in
      let (test_cov_post, bugfix_post) =
        List.partition is_additive_test_only_commit unexempt_post in
      let f_gate =
        mk_commit_finding ~rule:"human_gate_fix" ~severity:Minor
          ~threshold:"> 0 human-gate commits"
          ~summary_prefix:"commit(s) authored while planned human-gate was open before goal_fin"
          ~quest:qe.qe_quest gate_fixes in
      let f_test_cov =
        mk_commit_finding ~rule:"post_land_test_coverage" ~severity:Minor
          ~threshold:"> 0 additive post-land test-only commits"
          ~summary_prefix:"additive post-land test-only commit(s) after final node_fin"
          ~quest:qe.qe_quest test_cov_post in
      let f_post =
        mk_commit_finding ~rule:"post_land_bugfix" ~severity:Major
          ~threshold:"> 0 post-land commits"
          ~summary_prefix:"non-status fix commit(s) after final node_fin"
          ~quest:qe.qe_quest bugfix_post in
      List.filter_map Fun.id [ f_gate; f_test_cov; f_post ]) ev.ev_quests

(* Intentional owner gates: approved --kind human-gate and human-actor nodes
   surfaced cleanly without inflating human_steer defects (warden-planned-gates
   gate.1, quest-maps map.0). *)
let planned_gates_of ev =
  List.concat_map (fun qe ->
      List.concat_map (fun ne ->
          if not (is_planned_gate_kind ne.ne_kind) then []
          else
            List.filter_map (fun e ->
                if not e.le_refused && e.le_edge = "approve" && e.le_to = "landed" then
                  Some { pg_quest = qe.qe_quest; pg_node = ne.ne_node;
                         pg_kind = ne.ne_kind; pg_cycle = e.le_cycle;
                         pg_decider = e.le_decider; pg_reason = e.le_reason }
                else None) ne.ne_entries) qe.qe_nodes) ev.ev_quests

(* Layer-1 side of human_steer: explicit block edges / blocked escalations
   on non-planned-gate nodes. *)
let plug_human_steer_block ev =
  List.concat_map (fun qe ->
      List.concat_map (fun ne ->
          if is_planned_gate_kind ne.ne_kind then []
          else
            List.filter_map (fun e ->
                if not e.le_refused && (e.le_edge = "block" || e.le_to = "blocked") then
                  Some { rule = "human_steer"; layer = Git; severity = Major;
                         quest = qe.qe_quest; node = ne.ne_node; cycle = e.le_cycle;
                         observed = (if e.le_edge = "block" then "block edge" else "escalated to blocked");
                         threshold = "0 human escalations";
                         evidence_ref = Printf.sprintf "ledger:%s:c%d" ne.ne_node e.le_cycle;
                         summary = Printf.sprintf "node blocked on cycle %d (%s)" e.le_cycle
                                     (if e.le_reason = "" then "human decision owed" else e.le_reason) }
                else None) ne.ne_entries) qe.qe_nodes) ev.ev_quests

(* ---------- Layer 2 plugs (session-trace) ---------- *)

(* 9. tool_retry_loop: >= 3 consecutive wholly-failing turns sharing a
   failure signature (running intersection across the streak), or >= 3
   distinct turns failing the same (te_name, te_cmd_head, te_err_sig).
   Parallel calls in one planner turn share te_turn and count as 1 turn
   (Ticket #11); distinct red probes under a shared sandbox prefix do not
   collapse into a loop (Ticket #157). *)
let tool_event_turn_key (e : Tx.tool_event) =
  if e.te_turn > 0 then e.te_turn else e.te_step

let group_events_by_turn (events : Tx.tool_event list) =
  let rec flush cur_key cur_evs acc = function
    | [] ->
        let acc = if cur_evs = [] then acc else (cur_key, List.rev cur_evs) :: acc in
        List.rev acc
    | e :: rest ->
        let k = tool_event_turn_key e in
        if cur_evs = [] then flush k [ e ] acc rest
        else if k = cur_key then flush cur_key (e :: cur_evs) acc rest
        else flush k [ e ] ((cur_key, List.rev cur_evs) :: acc) rest in
  flush 0 [] [] events

let tool_error_key (e : Tx.tool_event) =
  (e.te_name, e.te_cmd_head, e.te_err_sig)

let plug_tool_retry_loop ev =
  List.concat_map (fun qe ->
      List.filter_map (fun (tr : Tx.joined_trace) ->
          let batches = group_events_by_turn tr.jt_events in
          let best_streak = ref (0, 0) in
          let cur_streak = ref (0, 0, []) in
          let by_sig : (string * string * string, int list * int) Hashtbl.t = Hashtbl.create 8 in
          List.iter (fun (tk, batch) ->
              let errs = List.filter (fun (e : Tx.tool_event) -> e.te_error) batch in
              let has_ok = List.exists (fun (e : Tx.tool_event) -> not e.te_error) batch in
              (match errs with
               | first_err :: _ when not has_ok ->
                   let turn_keys = errs |> List.map tool_error_key |> List.sort_uniq compare in
                   let (cnt, st, active) = !cur_streak in
                   let next =
                     if cnt = 0 then (1, first_err.te_step, turn_keys)
                     else
                       let inter = List.filter (fun k -> List.mem k turn_keys) active in
                       if inter <> [] then (cnt + 1, st, inter)
                       else (1, first_err.te_step, turn_keys) in
                   cur_streak := next;
                   let (ncnt, nst, _) = next in
                   if ncnt > fst !best_streak then best_streak := (ncnt, nst)
               | _ ->
                   cur_streak := (0, 0, []));
              List.iter (fun (e : Tx.tool_event) ->
                  if e.te_cmd_head <> "" || e.te_err_sig <> "" then begin
                    let k = tool_error_key e in
                    match Hashtbl.find_opt by_sig k with
                    | None -> Hashtbl.replace by_sig k ([ tk ], e.te_step)
                    | Some (turns, fs) ->
                        if not (List.mem tk turns) then
                          Hashtbl.replace by_sig k (tk :: turns, fs)
                  end) errs) batches;
          let best_cmd = Hashtbl.fold (fun (_, cmd, esig) (turns, fs) acc ->
              let c = List.length turns in
              let label = if cmd <> "" then cmd else esig in
              match acc with
              | None -> Some (c, fs, label)
              | Some (bc, _, _) -> if c > bc then Some (c, fs, label) else acc) by_sig None in
          let streak_n, streak_step = !best_streak in
          let cmd_hit = match best_cmd with Some (c, fs, label) when c >= 3 -> Some (c, fs, label) | _ -> None in
          if streak_n >= 3 then
            Some { rule = "tool_retry_loop"; layer = Session; severity = Major;
                   quest = qe.qe_quest; node = tr.jt_node; cycle = tr.jt_cycle;
                   observed = Printf.sprintf "%d consecutive failing turns" streak_n;
                   threshold = ">= 3 failing turns";
                   evidence_ref = Printf.sprintf "tx:%s#step:%d" tr.jt_path streak_step;
                   summary = Printf.sprintf "%s hit %d consecutive failing turns" tr.jt_role streak_n }
          else match cmd_hit with
            | Some (c, fs, label) ->
                Some { rule = "tool_retry_loop"; layer = Session; severity = Major;
                       quest = qe.qe_quest; node = tr.jt_node; cycle = tr.jt_cycle;
                       observed = Printf.sprintf "%dx failing %S" c label;
                       threshold = ">= 3 identical failing cmd turns";
                       evidence_ref = Printf.sprintf "tx:%s#step:%d" tr.jt_path fs;
                       summary = Printf.sprintf "%s repeated failing command across %d turns (%s)" tr.jt_role c label }
            | None -> None) qe.qe_traces) ev.ev_quests

(* 10. full_gate_in_author: author window ran `make check-full` > 1x before handoff *)
let plug_full_gate_in_author ev =
  List.concat_map (fun qe ->
      List.filter_map (fun (tr : Tx.joined_trace) ->
          if tr.jt_role <> "author" then None
          else
            let hits = List.filter (fun (e : Tx.tool_event) ->
                Tx.contains e.te_cmd_head "make check-full") tr.jt_events in
            let n = List.length hits in
            if n > 1 then
              let second_step = (List.nth hits 1).te_step in
              Some { rule = "full_gate_in_author"; layer = Session; severity = Minor;
                     quest = qe.qe_quest; node = tr.jt_node; cycle = tr.jt_cycle;
                     observed = Printf.sprintf "%dx make check-full" n;
                     threshold = "> 1x in author window";
                     evidence_ref = Printf.sprintf "tx:%s#step:%d" tr.jt_path second_step;
                     summary = Printf.sprintf "author ran make check-full %dx in one cycle; use make check for inner loop" n }
            else None) qe.qe_traces) ev.ev_quests

(* 11. context_bloat / compact_advisory (Ticket #105): model-aware effective
       context ceiling (400k / 320k advisory for 1M-class models to prevent
       context rot; 200k / 160k advisory for 200k-class models; harness
       fallback 500k agy / 150k claude/pi strictly when jt_model is unknown or
       other). Exceeding ctx_limit or turns > 45 emits Minor context_bloat;
       author context in [80%, 100%] of ctx_limit emits mutually exclusive
       Minor compact_advisory. Deduplicated per (quest, jt_run) keeping highest
       band then peak context/turns so one multi-node inline author session
       emits only its highest-band finding, never double-firing both rules. *)
let is_1m_model m =
  m = "neon" || String.starts_with ~prefix:"neon-" m
  || m = "carbon" || String.starts_with ~prefix:"carbon-" m
  || String.ends_with ~suffix:"-1m" m
  || String.ends_with ~suffix:"[1m]" m
  || String.starts_with ~prefix:"gemini-2.5-" m
  || String.starts_with ~prefix:"gemini-3-" m
  || String.starts_with ~prefix:"gemini-4-" m

let is_200k_model m =
  m = "astra" || String.starts_with ~prefix:"astra-" m
  || String.starts_with ~prefix:"claude-" m
  || String.starts_with ~prefix:"gpt-" m
  || String.starts_with ~prefix:"grok-" m

let context_limit_of_trace (tr : Tx.joined_trace) : string * int =
  let m = String.lowercase_ascii (String.trim tr.jt_model) in
  if is_1m_model m then (m, 400_000)
  else if is_200k_model m then (m, 200_000)
  else if String.starts_with ~prefix:"agy:" tr.jt_run then ("agy", 500_000)
  else ("claude/pi", 150_000)

let plug_context_bloat ev =
  List.concat_map (fun qe ->
      let best_by_run = Hashtbl.create 8 in
      List.iter (fun (tr : Tx.joined_trace) ->
          let (label, ctx_limit) = context_limit_of_trace tr in
          let advisory_limit = (ctx_limit * 80) / 100 in
          let turn_limit = 45 in
          let last_step = match List.rev tr.jt_events with
            | e :: _ -> e.te_step
            | [] -> tr.jt_turns in
          let cand =
            if tr.jt_context_end > ctx_limit then
              Some ((2, tr.jt_context_end, tr.jt_turns),
                    { rule = "context_bloat"; layer = Session; severity = Minor;
                      quest = qe.qe_quest; node = tr.jt_node; cycle = tr.jt_cycle;
                      observed = Printf.sprintf "%dk tok (%d turns)" (tr.jt_context_end / 1000) tr.jt_turns;
                      threshold = Printf.sprintf "> %dk tok (%s)" (ctx_limit / 1000) label;
                      evidence_ref = Printf.sprintf "tx:%s#step:%d" tr.jt_path last_step;
                      summary = Printf.sprintf "%s context reached %dk tokens (> %dk %s limit)"
                                  tr.jt_role (tr.jt_context_end / 1000) (ctx_limit / 1000) label })
            else if tr.jt_turns > turn_limit then
              Some ((2, tr.jt_context_end, tr.jt_turns),
                    { rule = "context_bloat"; layer = Session; severity = Minor;
                      quest = qe.qe_quest; node = tr.jt_node; cycle = tr.jt_cycle;
                      observed = Printf.sprintf "%d turns (%dk tok)" tr.jt_turns (tr.jt_context_end / 1000);
                      threshold = Printf.sprintf "> %d turns" turn_limit;
                      evidence_ref = Printf.sprintf "tx:%s#step:%d" tr.jt_path last_step;
                      summary = Printf.sprintf "%s session took %d turns (> %d)" tr.jt_role tr.jt_turns turn_limit })
            else if tr.jt_role = "author" && tr.jt_context_end >= advisory_limit then
              Some ((1, tr.jt_context_end, tr.jt_turns),
                    { rule = "compact_advisory"; layer = Session; severity = Minor;
                      quest = qe.qe_quest; node = tr.jt_node; cycle = tr.jt_cycle;
                      observed = Printf.sprintf "%dk tok (%d turns)" (tr.jt_context_end / 1000) tr.jt_turns;
                      threshold = Printf.sprintf ">= %dk tok (80%% of %s limit)" (advisory_limit / 1000) label;
                      evidence_ref = Printf.sprintf "tx:%s#step:%d" tr.jt_path last_step;
                      summary = Printf.sprintf "author context reached %dk tokens (>= 80%% of %dk %s limit); run /compact before next node"
                                  (tr.jt_context_end / 1000) (ctx_limit / 1000) label })
            else None in
          match cand with
          | None -> ()
          | Some (score, finding) ->
              let key = if tr.jt_run <> "" then tr.jt_run else tr.jt_node ^ "|" ^ string_of_int tr.jt_cycle in
              (match Hashtbl.find_opt best_by_run key with
               | Some (prev_score, _) when prev_score >= score -> ()
               | _ -> Hashtbl.replace best_by_run key (score, finding))) qe.qe_traces;
      Hashtbl.fold (fun _ (_, f) acc -> f :: acc) best_by_run []) ev.ev_quests

(* 12. human_steer (Layer 2 session side): > 0 mid-node USER_INPUT inside
   author window on non-planned-gate nodes. *)
let plug_human_steer_session ev =
  List.concat_map (fun qe ->
      let is_human_gate node =
        List.exists (fun ne -> ne.ne_node = node && is_planned_gate_kind ne.ne_kind) qe.qe_nodes in
      List.filter_map (fun (tr : Tx.joined_trace) ->
          if tr.jt_role <> "author" || is_human_gate tr.jt_node then None
          else match tr.jt_user_steps with
            | [] -> None
            | (first_step, _) :: _ as steps ->
                let n = List.length steps in
                Some { rule = "human_steer"; layer = Session; severity = Major;
                       quest = qe.qe_quest; node = tr.jt_node; cycle = tr.jt_cycle;
                       observed = Printf.sprintf "%d mid-node user inputs" n;
                       threshold = "> 0 mid-node steers";
                       evidence_ref = Printf.sprintf "tx:%s#step:%d" tr.jt_path first_step;
                       summary = Printf.sprintf "human steered author %dx mid-node (first at step %d)" n first_step })
        qe.qe_traces) ev.ev_quests

(* 13. design_followup_unlanded (warden.1): red_chair finding with
   disposition="followup_node" whose target node never landed in ledger. *)
let node_is_terminal (ne : node_evidence) =
  ne.ne_state = "landed" || ne.ne_state = "deleted"

let quest_is_goal_fin (qe : quest_evidence) =
  qe.qe_nodes <> [] && List.for_all node_is_terminal qe.qe_nodes

let contains_token ~haystack ~needle =
  let hn = String.length haystack and nn = String.length needle in
  if nn = 0 || nn > hn then false
  else
    let is_id_char c =
      (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
      || (c >= '0' && c <= '9') || c = '_' || c = '-' || c = '.' in
    let rec at i =
      if i + nn > hn then false
      else if String.sub haystack i nn = needle then
        let left_ok = i = 0 || not (is_id_char haystack.[i - 1]) in
        let right_ok = i + nn = hn || not (is_id_char haystack.[i + nn]) in
        if left_ok && right_ok then true else at (i + 1)
      else at (i + 1) in
    at 0

let resolve_followup_target (spec : Quest_spec.t) target =
  let t = String.trim target in
  let ns = Quest_spec.nodes spec in
  match List.find_opt (fun (n : Quest_spec.node_spec) -> n.id = t || n.node = t) ns with
  | Some n -> n.id
  | None ->
      (match
         List.find_opt
           (fun (n : Quest_spec.node_spec) ->
             contains_token ~haystack:t ~needle:n.id
             || contains_token ~haystack:t ~needle:n.node)
           ns
       with
       | Some n -> n.id
       | None -> t)

let plug_design_followup_unlanded ev =
  List.concat_map (fun qe ->
      match Option.bind qe.qe_quest_spec (fun s -> s.chapters.ch_red_chair) with
      | None -> []
      | Some rc ->
          let spec = Option.get qe.qe_quest_spec in
          let goal_fin = quest_is_goal_fin qe in
          List.filter_map (fun (f : Quest_spec.red_chair_finding) ->
              if f.rc_disposition <> "followup_node" then None
              else
                let raw_target = Option.value ~default:"" f.rc_resolution |> String.trim in
                let target_id = resolve_followup_target spec raw_target in
                let matched_opt =
                  if target_id = "" then None
                  else
                    List.find_opt (fun ne ->
                      ne.ne_node = target_id || ne.ne_node = raw_target) qe.qe_nodes in
                let landed =
                  match matched_opt with
                  | Some ne -> ne.ne_state = "landed"
                  | None -> false in
                let missing_completely = qe.qe_nodes <> [] && matched_opt = None in
                if (not landed) && (goal_fin || missing_completely) then
                  let label = if raw_target = "" then "(unspecified)" else raw_target in
                  Some {
                    rule = "design_followup_unlanded";
                    layer = Git;
                    severity = Major;
                    quest = qe.qe_quest;
                    node = target_id;
                    cycle = 0;
                    observed = Printf.sprintf "followup_node %s not landed" label;
                    threshold = "every red_chair followup_node landed";
                    evidence_ref = Printf.sprintf "quest:%s#red_chair:%s" qe.qe_quest f.rc_id;
                    summary = Printf.sprintf "red_chair finding %s designated followup_node %s which never landed" f.rc_id label;
                  }
                else None)
            rc.rc_findings)
    ev.ev_quests

(* 14. open_questions_survived (warden.1): quest reached goal_fin with
   non-empty chapters.red_chair.open_questions still recorded in quest.json. *)
let plug_open_questions_survived ev =
  List.concat_map (fun qe ->
      if not (quest_is_goal_fin qe) then []
      else
        match Option.bind qe.qe_quest_spec (fun s -> s.chapters.ch_red_chair) with
        | Some rc when rc.rc_open_questions <> [] ->
            let n = List.length rc.rc_open_questions in
            [ {
                rule = "open_questions_survived";
                layer = Git;
                severity = Major;
                quest = qe.qe_quest;
                node = "";
                cycle = 0;
                observed = Printf.sprintf "%d open questions at goal_fin" n;
                threshold = "0 open_questions at goal_fin";
                evidence_ref = Printf.sprintf "quest:%s#chapters.red_chair" qe.qe_quest;
                summary = Printf.sprintf "%d red_chair open_questions survived to goal_fin" n;
              } ]
        | _ -> [])
    ev.ev_quests

let is_red_ink_simplification_cut (qe : quest_evidence) (sess : Red_ink.session) =
  match sess.s_baseline_metrics, qe.qe_red_ink_current_metrics with
  | Some baseline, Some current -> Red_ink.is_simplification_cut ~baseline ~current
  | _ -> false

(* 15. red_ink_slice_thrash (Layer 1, Ticket #36 + Ticket #47 + Ticket #51): reuses
   Red_ink.eval_breaker directly; fires when any event in the latest red-ink
   run trips Pause_and_reflect (8 turns / 2 pivots / 2 oscillations) or performs
   a Back jump. Pause_and_reflect is evaluated first and always stays Major.
   Otherwise, a single first Back jump (s_back_count = 1 && s_oscillations < 2)
   downgrades to Minor tagged [simplification-cut] during a verified shrinking
   Simplifier cut, or Minor tagged [exit-pass-fix] on a settled -> plan reopen;
   2nd+ Back jumps and other non-simplification Back jumps stay Major. *)
let plug_red_ink_slice_thrash ev =
  List.concat_map (fun qe ->
      match Red_ink.latest_run_events qe.qe_red_ink_events with
      | [] -> []
      | start_ev :: rest ->
          (match Red_ink.init_from_start ~target_kind:qe.qe_target_kind ~target_slug:qe.qe_quest start_ev with
           | Error _ -> []
           | Ok s0 ->
               let simp_cut = is_red_ink_simplification_cut qe s0 in
               let (_, hits_rev) =
                 List.fold_left (fun (sess, acc) (ev : Red_ink.event) ->
                     let next = Red_ink.apply_event sess ev in
                     let breaker =
                       Red_ink.eval_breaker
                         ~turns:next.s_turns_in_slice
                         ~pivots:next.s_pivots_in_slice
                         ~oscillations:next.s_oscillations in
                     let hit_opt =
                       if breaker = Red_ink.Pause_and_reflect then
                         let slice = next.s_current_slice in
                         Some (slice, {
                           rule = "red_ink_slice_thrash";
                           layer = Git;
                           severity = Major;
                           quest = qe.qe_quest;
                           node = "";
                           cycle = 0;
                           observed = Printf.sprintf "pause_and_reflect (turns=%d, pivots=%d, osc=%d)"
                             next.s_turns_in_slice next.s_pivots_in_slice next.s_oscillations;
                           threshold = "< 8 turns, < 2 pivots, < 2 oscillations";
                           evidence_ref = Printf.sprintf "red-ink:%s#%s" qe.qe_quest slice;
                           summary = Printf.sprintf "red-ink tripped PAUSE_AND_REFLECT on slice %s (turns=%d, pivots=%d, osc=%d)"
                             slice next.s_turns_in_slice next.s_pivots_in_slice next.s_oscillations;
                         })
                       else if ev.ev_kind = Red_ink.Back then
                         let slice = next.s_current_slice in
                         let is_simp_back =
                           simp_cut && next.s_back_count < 2 && next.s_oscillations < 2 in
                         let is_exit_pass_back =
                           sess.s_current_slice = "settled"
                           && slice = "plan"
                           && next.s_back_count = 1
                           && next.s_oscillations < 2 in
                         let (severity, tag) =
                           if is_simp_back then (Minor, " [simplification-cut]")
                           else if is_exit_pass_back then (Minor, " [exit-pass-fix]")
                           else (Major, "") in
                         Some (slice, {
                           rule = "red_ink_slice_thrash";
                           layer = Git;
                           severity;
                           quest = qe.qe_quest;
                           node = "";
                           cycle = 0;
                           observed = Printf.sprintf "back jump to %s (backs=%d)%s" slice next.s_back_count tag;
                           threshold = "0 back jumps & breaker clear";
                           evidence_ref = Printf.sprintf "red-ink:%s#%s" qe.qe_quest slice;
                           summary = Printf.sprintf "red-ink jumped back from %s to %s (backs=%d)%s"
                             sess.s_current_slice slice next.s_back_count tag;
                         })
                       else None in
                     let acc' =
                       match hit_opt with
                       | None -> acc
                       | Some (slice, f) ->
                           if f.severity = Minor
                              && List.exists (fun (s, old) -> s = slice && old.severity = Major) acc
                           then acc
                           else (slice, f) :: List.filter (fun (s, _) -> s <> slice) acc in
                     (next, acc'))
                   (s0, []) rest in
               List.rev_map snd hits_rev))
    ev.ev_quests

(* 16. red_ink_baseline_rewrite (Layer 1, Ticket #36 + Ticket #47 + Ticket #92):
   separates pre-Shape-LGTM exploratory refinement (Minor [pre-shape-lgtm],
   #shape) from post-Shape-LGTM late rework (Major [post-shape-lgtm], or Minor
   [simplification-cut] against s_shape_lgtm_metrics, #post-shape) via pure
   Red_ink.diff_items, listing bounded concrete dropped/added items. Legacy
   event logs without a Shape-LGTM snapshot fall back to full-baseline audit
   against s_baseline_metrics. *)
let format_diff_items (d : Red_ink.item_diff) =
  let cap = 3 in
  let fmt_list label xs =
    match xs with
    | [] -> None
    | _ ->
        let shown =
          List.filteri (fun i _ -> i < cap) xs
          |> List.map (fun s -> Printf.sprintf "%S" (Tx.clip ~max_chars:60 s)) in
        let extra = List.length xs - cap in
        let body =
          String.concat ", " shown
          ^ (if extra > 0 then Printf.sprintf " (+%d more)" extra else "") in
        Some (label ^ ": " ^ body) in
  match List.filter_map Fun.id [ fmt_list "dropped" d.di_dropped; fmt_list "added" d.di_added ] with
  | [] -> ""
  | parts -> " [" ^ String.concat "; " parts ^ "]"

let is_simplification_against (qe : quest_evidence) base_metrics_opt =
  match base_metrics_opt, qe.qe_red_ink_current_metrics with
  | Some baseline, Some current -> Red_ink.is_simplification_cut ~baseline ~current
  | _ -> false

let plug_red_ink_baseline_rewrite ev =
  List.concat_map (fun qe ->
      if qe.qe_red_ink_events = [] || qe.qe_red_ink_current_items = [] then []
      else
        match Red_ink.fold ~target_kind:qe.qe_target_kind ~target_slug:qe.qe_quest qe.qe_red_ink_events with
        | Error _ -> []
        | Ok sess ->
            if sess.s_baseline_items = [] then []
            else
              let has_shape_lgtm =
                List.exists (fun (r : Red_ink.lgtm_record) -> r.lg_slice = "shape") sess.s_lgtm_history in
              let mk_pre (d : Red_ink.item_diff) =
                if d.di_ratio <= 0.50 then None
                else
                  let pct = d.di_ratio *. 100. in
                  Some {
                    rule = "red_ink_baseline_rewrite";
                    layer = Git;
                    severity = Minor;
                    quest = qe.qe_quest;
                    node = "";
                    cycle = 0;
                    observed = Printf.sprintf "%.0f%% shape/scope rewritten [pre-shape-lgtm]" pct;
                    threshold = "> 50% shape/scope rewritten";
                    evidence_ref = Printf.sprintf "red-ink:%s#shape" qe.qe_quest;
                    summary = Printf.sprintf
                      "red-ink rewrote %.0f%% of baseline shape/scope before Shape LGTM (> 50%%) [pre-shape-lgtm]%s"
                      pct (format_diff_items d);
                  } in
              let mk_post ~base_metrics_opt ~phase_tag (d : Red_ink.item_diff) =
                if d.di_ratio <= 0.50 then None
                else
                  let pct = d.di_ratio *. 100. in
                  let is_simp = is_simplification_against qe base_metrics_opt in
                  let simp_tag = if is_simp then " [simplification-cut]" else "" in
                  let tags = phase_tag ^ simp_tag in
                  Some {
                    rule = "red_ink_baseline_rewrite";
                    layer = Git;
                    severity = if is_simp then Minor else Major;
                    quest = qe.qe_quest;
                    node = "";
                    cycle = 0;
                    observed = Printf.sprintf "%.0f%% shape/scope rewritten%s" pct tags;
                    threshold = "> 50% shape/scope rewritten";
                    evidence_ref = Printf.sprintf "red-ink:%s#post-shape" qe.qe_quest;
                    summary = Printf.sprintf
                      "red-ink rewrote %.0f%% of baseline shape/scope items (> 50%%)%s%s"
                      pct tags (format_diff_items d);
                  } in
              match sess.s_shape_lgtm_items with
              | Some shape_items ->
                  let d_pre = Red_ink.diff_items ~baseline:sess.s_baseline_items ~current:shape_items in
                  let d_post = Red_ink.diff_items ~baseline:shape_items ~current:qe.qe_red_ink_current_items in
                  List.filter_map Fun.id [
                    mk_pre d_pre;
                    mk_post ~base_metrics_opt:sess.s_shape_lgtm_metrics ~phase_tag:" [post-shape-lgtm]" d_post;
                  ]
              | None when not has_shape_lgtm ->
                  let d_pre =
                    Red_ink.diff_items ~baseline:sess.s_baseline_items ~current:qe.qe_red_ink_current_items in
                  Option.to_list (mk_pre d_pre)
              | None ->
                  (* Legacy event stream without Shape-LGTM snapshot in Advance payload_json *)
                  let d =
                    Red_ink.diff_items ~baseline:sess.s_baseline_items ~current:qe.qe_red_ink_current_items in
                  Option.to_list (mk_post ~base_metrics_opt:sess.s_baseline_metrics ~phase_tag:"" d))
    ev.ev_quests

(* 17 & 18. plug_red_ink_integrity (Layer 2, Ticket #36 + Ticket #48):
   - red_ink_lgtm_unverified (Major): every Advance / Resume owner_quote must
     appear in session human_turns (USER_INPUT + ask_question / AskUserQuestion
     TOOL_RESULT) inside its slice window; explicit owner auto-red-ink
     delegation quotes on Advance verify against [delegation_floor_ts, ev_ts]
     (initialized to start_ts and reset to ev_ts on Resume).
   - red_ink_tick_drift (Major): flags glaring tick omission in any slice window:
     (turns >= 5 && ticks < 2) || (turns >= 4 && ticks == 0). *)
type red_ink_window = {
  rw_slice : string;
  rw_start_ts : float option;
  rw_end_ts : float option;
  rw_inclusive_start : bool;
  rw_ticks : int;
}

let is_auto_red_ink_delegation_quote q =
  let norm = Red_ink.normalize_item q in
  Tx.contains norm "auto-red-ink"
  || Tx.contains norm "auto red-ink"
  || Tx.contains norm "auto red ink"

let red_ink_quote_of_event (ev : Red_ink.event) =
  let pj = Red_ink.parse_payload ev.ev_payload_json in
  Red_ink.p_str pj "owner_quote"

let red_ink_from_slice_of_event ~fallback (ev : Red_ink.event) =
  let pj = Red_ink.parse_payload ev.ev_payload_json in
  match Red_ink.p_str_opt pj "from_slice" with
  | Some s -> s
  | None -> fallback

let turns_in_quote_window ~prev_ts ~ev_ts (turns : Tx.human_turn list) =
  match prev_ts, ev_ts with
  | Some lo, Some hi ->
      let lo_eff = if hi <= lo then lo -. 2. else lo in
      let hi_eff = hi +. 2. in
      List.filter (fun (ht : Tx.human_turn) ->
          ht.ht_ts = 0. || (ht.ht_ts >= lo_eff && ht.ht_ts <= hi_eff)) turns
  | None, Some hi ->
      let hi_eff = hi +. 2. in
      List.filter (fun (ht : Tx.human_turn) -> ht.ht_ts = 0. || ht.ht_ts <= hi_eff) turns
  | _, None -> turns

let qa_question_prefixes = [
  "what"; "why"; "how"; "where"; "explain"; "research"; "check";
  "can you"; "could you"; "does"; "is";
]

let qa_edit_or_approval_verbs = [
  "lgtm"; "approve"; "adopt"; "change"; "edit"; "update"; "rename";
  "cut"; "drop"; "add"; "remove"; "move"; "split"; "merge";
]

let starts_with_word s prefix =
  let pn = String.length prefix and sn = String.length s in
  sn >= pn
  && String.sub s 0 pn = prefix
  && (sn = pn
      || match s.[pn] with
         | ' ' | '?' | ':' | ',' | ';' | '.' | '-' | '\'' -> true
         | _ -> false)

(* Pure Q&A/research turn predicate (Ticket #59): exempts non-mutating
   questions/research turns (no nearby edges, no approval/edit verbs)
   from inflating red_ink_tick_drift counts. *)
let is_qa_or_research_fields ~nearby_edges ~human_said =
  if nearby_edges <> [] then false
  else
    let norm = String.lowercase_ascii (Tx.collapse_ws human_said) in
    norm <> ""
    && not (List.exists (fun v -> Tx.has_word norm v) qa_edit_or_approval_verbs)
    && (String.ends_with ~suffix:"?" norm
        || List.exists (fun p -> starts_with_word norm p) qa_question_prefixes)

let count_turns_in_slice_window (w : red_ink_window) (turns : Tx.human_turn list) =
  match w.rw_start_ts with
  | None -> 0
  | Some lo ->
      List.fold_left (fun acc (ht : Tx.human_turn) ->
          if ht.ht_ts <= 0.
             || is_qa_or_research_fields ~nearby_edges:ht.ht_nearby_edges ~human_said:ht.ht_human_said
          then acc
          else
            let ge_lo = if w.rw_inclusive_start then ht.ht_ts >= lo else ht.ht_ts > lo in
            let le_hi = match w.rw_end_ts with None -> true | Some hi -> ht.ht_ts <= hi in
            if ge_lo && le_hi then acc + 1 else acc) 0 turns

let check_lgtm_quote ~quest ~slice ~prev_ts ~ev_ts ~turns (ev : Red_ink.event) unv_acc =
  let raw_quote = red_ink_quote_of_event ev in
  let norm_q = Red_ink.normalize_item raw_quote in
  let win_turns = turns_in_quote_window ~prev_ts ~ev_ts turns in
  let matched =
    norm_q <> ""
    && List.exists (fun (ht : Tx.human_turn) ->
           Tx.contains (Red_ink.normalize_item ht.ht_human_said) norm_q)
         win_turns in
  if matched then unv_acc
  else
    {
      rule = "red_ink_lgtm_unverified";
      layer = Session;
      severity = Major;
      quest;
      node = "";
      cycle = 0;
      observed = Printf.sprintf "quote %S not in human turns" (Tx.clip ~max_chars:60 raw_quote);
      threshold = "owner_quote verbatim in human_turns";
      evidence_ref = Printf.sprintf "red-ink:%s#%s" quest slice;
      summary = Printf.sprintf "red-ink %s quote on slice %s was not found in session human turns"
        (Red_ink.event_kind_to_string ev.ev_kind) slice;
    } :: unv_acc

let red_ink_integrity_step ~quest ~turns ~init_win
    (cur_slice, prev_boundary_ts, delegation_floor_ts, win_opt, wins_acc, unv_acc) (ev : Red_ink.event) =
  let ev_ts = Tx.seconds ev.ev_ts in
  let close_win () =
    match win_opt with
    | Some w -> { w with rw_end_ts = ev_ts } :: wins_acc
    | None -> wins_acc in
  let open_next_win slice =
    { rw_slice = slice; rw_start_ts = ev_ts; rw_end_ts = None;
      rw_inclusive_start = false; rw_ticks = 0 } in
  match ev.ev_kind with
  | Red_ink.Tick ->
      let win_opt' = Option.map (fun w -> { w with rw_ticks = w.rw_ticks + 1 }) win_opt in
      (cur_slice, prev_boundary_ts, delegation_floor_ts, win_opt', wins_acc, unv_acc)
  | Red_ink.Advance ->
      let slice = red_ink_from_slice_of_event ~fallback:cur_slice ev in
      let quote_prev_ts =
        if is_auto_red_ink_delegation_quote (red_ink_quote_of_event ev)
        then delegation_floor_ts
        else prev_boundary_ts in
      let unv_acc' = check_lgtm_quote ~quest ~slice ~prev_ts:quote_prev_ts ~ev_ts ~turns ev unv_acc in
      let next_win = if ev.ev_slice = "settled" then None else Some (open_next_win ev.ev_slice) in
      (ev.ev_slice, ev_ts, delegation_floor_ts, next_win, close_win (), unv_acc')
  | Red_ink.Resume ->
      let slice = if ev.ev_slice <> "" then ev.ev_slice else cur_slice in
      let unv_acc' = check_lgtm_quote ~quest ~slice ~prev_ts:prev_boundary_ts ~ev_ts ~turns ev unv_acc in
      (cur_slice, ev_ts, ev_ts, win_opt, wins_acc, unv_acc')
  | Red_ink.Back ->
      (ev.ev_slice, ev_ts, delegation_floor_ts, Some (open_next_win ev.ev_slice), close_win (), unv_acc)
  | Red_ink.Finish | Red_ink.Cancel ->
      (ev.ev_slice, ev_ts, delegation_floor_ts, None, close_win (), unv_acc)
  | Red_ink.Start ->
      (ev.ev_slice, ev_ts, ev_ts, Some { init_win with rw_slice = ev.ev_slice; rw_start_ts = ev_ts }, wins_acc, unv_acc)

let check_red_ink_integrity_for_quest (qe : quest_evidence) =
  if qe.qe_red_ink_events = [] || qe.qe_red_ink_human_turns = [] then []
  else
    match Red_ink.latest_run_events qe.qe_red_ink_events with
    | [] -> []
    | start_ev :: rest ->
        let turns = qe.qe_red_ink_human_turns in
        let start_ts = Tx.seconds start_ev.ev_ts in
        let init_win = {
          rw_slice = start_ev.ev_slice;
          rw_start_ts = start_ts;
          rw_end_ts = None;
          rw_inclusive_start = true;
          rw_ticks = 0;
        } in
        let (_, _, _, cur_win_opt, closed_wins_rev, unverified_rev) =
          List.fold_left
            (red_ink_integrity_step ~quest:qe.qe_quest ~turns ~init_win)
            (start_ev.ev_slice, start_ts, start_ts, Some init_win, [], []) rest in
        let all_wins =
          List.rev (match cur_win_opt with Some w -> w :: closed_wins_rev | None -> closed_wins_rev) in
        let drift_findings =
          List.filter_map (fun (w : red_ink_window) ->
              let n_turns = count_turns_in_slice_window w turns in
              if (n_turns >= 5 && w.rw_ticks < 2) || (n_turns >= 4 && w.rw_ticks = 0) then
                Some {
                  rule = "red_ink_tick_drift";
                  layer = Session;
                  severity = Major;
                  quest = qe.qe_quest;
                  node = "";
                  cycle = 0;
                  observed = Printf.sprintf "%d human turns with %d tick(s)" n_turns w.rw_ticks;
                  threshold = "< 4 turns w/ 0 ticks & < 5 turns w/ < 2 ticks";
                  evidence_ref = Printf.sprintf "red-ink:%s#%s" qe.qe_quest w.rw_slice;
                  summary = Printf.sprintf "slice %s had %d human turns but only %d red-ink tick(s)"
                    w.rw_slice n_turns w.rw_ticks;
                }
              else None) all_wins in
        List.rev unverified_rev @ drift_findings

let plug_red_ink_integrity ev =
  List.concat_map check_red_ink_integrity_for_quest ev.ev_quests

(* ---------- pipeline & sorting ---------- *)

let layer1_plugs = [
  plug_multi_active_quest;
  plug_missing_repo_config;
  plug_cycle_outlier;
  plug_minor_only_bounce;
  plug_vacuous_test_bounce;
  plug_grade_inversion;
  plug_coverage_gap;
  plug_desk_leak;
  plug_post_land_commits;
  plug_human_steer_block;
  plug_design_followup_unlanded;
  plug_open_questions_survived;
  plug_red_ink_slice_thrash;
  plug_red_ink_baseline_rewrite;
]

let layer2_plugs = [
  plug_tool_retry_loop;
  plug_full_gate_in_author;
  plug_context_bloat;
  plug_human_steer_session;
]

let sev_rank = function Major -> 0 | Minor -> 1
let layer_rank = function Git -> 0 | Session -> 1

let compare_finding a b =
  let c = compare (sev_rank a.severity) (sev_rank b.severity) in
  if c <> 0 then c else
  let c = compare (layer_rank a.layer) (layer_rank b.layer) in
  if c <> 0 then c else
  let c = String.compare a.quest b.quest in
  if c <> 0 then c else
  let c = String.compare a.node b.node in
  if c <> 0 then c else
  let c = compare a.cycle b.cycle in
  if c <> 0 then c else
  let c = String.compare a.rule b.rule in
  if c <> 0 then c else
  String.compare a.evidence_ref b.evidence_ref

let sort_findings fs = List.sort compare_finding fs

let standalone_session_plugs = [
  plug_tool_retry_loop;
  plug_context_bloat;
]

let run ev =
  if ev.ev_scope = "session" then
    let has_traces = List.exists (fun q -> q.qe_traces <> []) ev.ev_quests in
    let l2 = if has_traces then List.concat_map (fun p -> p ev) standalone_session_plugs else [] in
    sort_findings l2
  else
    let l1 = List.concat_map (fun p -> p ev) layer1_plugs in
    let has_traces = List.exists (fun q -> q.qe_traces <> []) ev.ev_quests in
    let l2 = if has_traces then List.concat_map (fun p -> p ev) layer2_plugs else [] in
    let has_red_ink =
      List.exists (fun q -> q.qe_red_ink_events <> [] && q.qe_red_ink_human_turns <> []) ev.ev_quests in
    let l2_red_ink = if has_red_ink then plug_red_ink_integrity ev else [] in
    sort_findings (l1 @ l2 @ l2_red_ink)

(* ---------- serialization (JSON + table) ---------- *)

let layer_str = function Git -> "git" | Session -> "session"
let severity_str = function Major -> "major" | Minor -> "minor"

let sessions_scanned ev =
  let seen = Hashtbl.create 16 in
  List.iter (fun qe ->
      List.iter (fun (tr : Tx.joined_trace) ->
          Hashtbl.replace seen (tr.jt_run, tr.jt_path) ()) qe.qe_traces) ev.ev_quests;
  Hashtbl.length seen

let finding_to_json f =
  `Assoc [
    ("rule", `String f.rule);
    ("layer", `String (layer_str f.layer));
    ("severity", `String (severity_str f.severity));
    ("quest", `String f.quest);
    ("node", `String f.node);
    ("cycle", `Int f.cycle);
    ("observed", `String f.observed);
    ("threshold", `String f.threshold);
    ("evidence_ref", `String f.evidence_ref);
    ("summary", `String f.summary);
  ]

let counts_json findings =
  let by_rule = Hashtbl.create 16 in
  let git_n = ref 0 and ses_n = ref 0 in
  List.iter (fun f ->
      let prev = Option.value (Hashtbl.find_opt by_rule f.rule) ~default:0 in
      Hashtbl.replace by_rule f.rule (prev + 1);
      match f.layer with Git -> incr git_n | Session -> incr ses_n) findings;
  let rule_pairs =
    Hashtbl.fold (fun k v acc -> (k, `Int v) :: acc) by_rule []
    |> List.sort (fun (a, _) (b, _) -> String.compare a b) in
  `Assoc [
    ("by_rule", `Assoc rule_pairs);
    ("by_layer", `Assoc [ ("git", `Int !git_n); ("session", `Int !ses_n) ]);
    ("total", `Int (List.length findings));
  ]

let planned_gate_to_json pg =
  `Assoc [
    ("quest", `String pg.pg_quest);
    ("node", `String pg.pg_node);
    ("kind", `String pg.pg_kind);
    ("cycle", `Int pg.pg_cycle);
    ("decider", `String pg.pg_decider);
    ("reason", `String pg.pg_reason);
  ]

(* Read-only active scratchpad gotchas surfaced alongside planned_gates
   without inflating findings/counts (quest-scratchpad warden.1, Ticket #13). *)
let scratchpad_gotchas_of ev =
  List.concat_map (fun qe ->
      qe.qe_scratchpad_gotchas
      |> List.filter (fun (e : Scratchpad.entry) -> e.active && e.kind = Scratchpad.Gotcha)
      |> List.map (fun e -> (qe.qe_quest, e))) ev.ev_quests

let scratchpad_gotcha_to_json (quest, (e : Scratchpad.entry)) =
  `Assoc [
    ("quest", `String quest);
    ("id", `String e.id);
    ("node", `String e.node);
    ("key", Scratchpad.opt_str_json e.key);
    ("ts", `String e.ts);
    ("author", `String e.author);
    ("body", `String e.body);
    ("refs", `List (List.map (fun r -> `String r) e.refs));
  ]

let grade_rule_ids_of ev =
  let tbl = Hashtbl.create 16 in
  List.iter (fun qe ->
    List.iter (fun ne ->
      List.iter (fun e ->
        if (not e.le_refused) && e.le_edge = "grade" then
          List.iter (fun rid ->
            let prev = Option.value (Hashtbl.find_opt tbl rid) ~default:0 in
            Hashtbl.replace tbl rid (prev + 1)) e.le_rule_ids)
        ne.ne_entries)
      qe.qe_nodes)
    ev.ev_quests;
  Hashtbl.fold (fun k v acc -> (k, v) :: acc) tbl []
  |> List.sort (fun (a, _) (b, _) -> String.compare a b)

let feedback_rollup_of ev =
  let tbl = Hashtbl.create 16 in
  List.iter (fun fb ->
    List.iter (fun rid ->
      let prev = Option.value (Hashtbl.find_opt tbl rid) ~default:[] in
      if not (List.mem fb.fb_quest prev) then
        Hashtbl.replace tbl rid (fb.fb_quest :: prev)) fb.fb_rule_ids)
    ev.ev_feedback_records;
  Hashtbl.fold (fun rid qs acc -> (rid, List.sort String.compare qs) :: acc) tbl []
  |> List.sort (fun (r1, q1) (r2, q2) ->
       let c = Int.compare (List.length q2) (List.length q1) in
       if c <> 0 then c else String.compare r1 r2)

let to_json ev findings =
  let all_warnings =
    (if ev.ev_has_repo_config then [] else [ Backpack.warning_no_repo_config () ])
    @ List.map Metrics_io.transcript_warning_to_json (Metrics_io.dedup_warnings ev.ev_warnings) in
  let warnings_field =
    if all_warnings = [] then []
    else [ ("warnings", `List all_warnings) ] in
  let gates = planned_gates_of ev in
  let gotchas = scratchpad_gotchas_of ev in
  let grade_rules = grade_rule_ids_of ev in
  let fb_rollup = feedback_rollup_of ev in
  let quest_names =
    if ev.ev_scope = "session" || ev.ev_scope = "map" then []
    else List.map (fun q -> `String q.qe_quest) ev.ev_quests in
  let map_field =
    if ev.ev_scope = "map" then
      match ev.ev_quests with
      | qe :: _ -> [ ("map", `String qe.qe_quest) ]
      | [] -> []
    else [] in
  `Assoc ([
    ("ok", `Bool true);
    ("scope", `String ev.ev_scope);
  ] @ map_field @ [
    ("quests", `List quest_names);
    ("sessions_scanned", `Int (sessions_scanned ev));
    ("planned_gates", `List (List.map planned_gate_to_json gates));
    ("scratchpad_gotchas", `List (List.map scratchpad_gotcha_to_json gotchas));
    ("human_turns_count", `Int ev.ev_human_turns_count);
    ("findings", `List (List.map finding_to_json findings));
    ("counts", counts_json findings);
    ("grade_rule_ids", `Assoc (List.map (fun (r, n) -> (r, `Int n)) grade_rules));
    ("feedback_rollup", `List (List.map (fun (rid, qs) ->
      `Assoc [
        ("rule_id", `String rid);
        ("count", `Int (List.length qs));
        ("quests", `List (List.map (fun q -> `String q) qs));
      ]) fb_rollup));
  ] @ warnings_field)

let format_warning_lines warnings =
  Metrics_io.dedup_warnings warnings
  |> List.map (fun w -> Metrics_io.transcript_warning_to_line w ^ "\n")
  |> String.concat ""

let to_table ev findings =
  let nq = List.length ev.ev_quests in
  let ns = sessions_scanned ev in
  let np = List.length (planned_gates_of ev) in
  let ng = List.length (scratchpad_gotchas_of ev) in
  let gate_suffix =
    if np > 0 then Printf.sprintf " (%d planned gate%s)" np (if np = 1 then "" else "s")
    else "" in
  let gotcha_suffix =
    if ng > 0 then Printf.sprintf " (%d open gotcha%s)" ng (if ng = 1 then "" else "s")
    else "" in
  let warn_lines = format_warning_lines ev.ev_warnings in
  let body =
    if findings = [] then
      if ev.ev_scope = "map" then
        let map_slug = match ev.ev_quests with qe :: _ -> qe.qe_quest | [] -> "" in
        Printf.sprintf "warden (map %s): 0 findings, %d session(s) scanned%s%s\n"
          map_slug ns gate_suffix gotcha_suffix
      else
        Printf.sprintf "warden (%s): 0 findings across %d quest(s), %d session(s) scanned%s%s\n"
          ev.ev_scope nq ns gate_suffix gotcha_suffix
    else
      let rows = List.map (fun f ->
          [ f.rule; layer_str f.layer; severity_str f.severity;
            (if f.node <> "" then f.node else if f.quest <> "" then f.quest else "(repo)");
            (if f.cycle > 0 then Printf.sprintf "c%d" f.cycle else "-");
            f.observed; f.summary ]) findings in
      let hdr = [ "RULE"; "LAYER"; "SEV"; "NODE"; "CYCLE"; "OBSERVED"; "SUMMARY" ] in
      let table = Db.format_table hdr rows in
      if ng > 0 then
        table ^ Printf.sprintf "(%d open gotcha%s)\n" ng (if ng = 1 then "" else "s")
      else table in
  body ^ warn_lines

(* ---------- human-log & query (warden-planned-gates session.2) ---------- *)

type quest_session_event = {
  qse_sid : string;
  qse_harness : string;
  qse_phase : string;
  qse_ts : int;
}

type interaction = {
  i_phase : string;
  i_session_id : string;
  i_harness : string;
  i_step : int;
  i_ts : float;
  i_iso : string;
  i_source : string;
  i_agent_asked : string;
  i_human_said : string;
  i_nearby_edges : string list;
}

let is_qa_or_research_turn (it : interaction) =
  is_qa_or_research_fields ~nearby_edges:it.i_nearby_edges ~human_said:it.i_human_said

let parse_quest_session_events text =
  String.split_on_char '\n' text
  |> List.filter_map (fun ln ->
         let ln = String.trim ln in
         if ln = "" then None
         else
           try
             let j = Yojson.Safe.from_string ln in
             let sid = str_field "sid" j in
             let phase = str_field "phase" j in
             if sid = "" || phase = "" then None
             else
               let harness = let h = str_field "harness" j in if h = "" then "agy" else h in
               let ts = int_field "ts" 0 j in
               Some { qse_sid = sid; qse_harness = harness; qse_phase = phase; qse_ts = ts }
           with _ -> None)
  |> List.stable_sort (fun a b -> compare a.qse_ts b.qse_ts)

let assign_phase ~turn_ts ~events ~fallback =
  let sorted = List.stable_sort (fun a b -> compare a.qse_ts b.qse_ts) events in
  match sorted with
  | [] -> fallback
  | first :: _ ->
      if turn_ts <= 0. then first.qse_phase
      else
        let rec go best = function
          | [] -> best
          | e :: rest ->
              if float_of_int e.qse_ts <= turn_ts then go e.qse_phase rest
              else best in
        go first.qse_phase sorted

type ledger_window = {
  lw_first_ts : float;
  lw_last_ts : float;
  lw_terminal : bool;
}

let session_turn_floor ?(pad_s = 120.) ~event_min_ts ~mention_min_ts () =
  match event_min_ts, mention_min_ts with
  | None, None -> None
  | Some a, None -> Some (a -. pad_s)
  | None, Some b -> Some (b -. pad_s)
  | Some a, Some b -> Some (Float.min a b -. pad_s)

(* Compute [min_ts, max_ts] bounds for a quest's human-log / human_turns_count.
   Real quests with ledger entries scope to [first_edge_ts - pad, upper] so
   shared multi-quest sessions never starve the 200-row cap on earlier quests
   (Ticket #14). Proposed quests (no ledger) and explicit pre-induct phases
   (init | red-ink) fall back to session_turn_floor. When a session is
   explicitly Red-Ink-associated (Ticket #115), callers pass ?red_ink_floor to
   widen the lower bound strictly for that session without relaxing unrelated
   sessions. *)
let quest_window_bounds ?(pad_s = 120.) ?red_ink_floor ~ledger_window ~fin_max_ts ~session_floor ~phase () =
  let pre_induct = match phase with Some ("init" | "red-ink") -> true | _ -> false in
  match ledger_window with
  | None -> (session_floor, None)
  | Some _ when pre_induct -> (session_floor, None)
  | Some lw ->
      let base_min = lw.lw_first_ts -. pad_s in
      let min_ts =
        match red_ink_floor with
        | Some ri_lo -> Some (Float.min base_min ri_lo)
        | None -> Some base_min in
      let max_ts =
        if not lw.lw_terminal then None
        else
          let hi = match fin_max_ts with
            | Some f -> Float.max lw.lw_last_ts f
            | None -> lw.lw_last_ts in
          Some (hi +. pad_s) in
      (min_ts, max_ts)

let filter_turns_in_window ?min_ts ?max_ts ?after_step turns =
  List.filter (fun (ht : Tx.human_turn) ->
      let step_ok = match after_step with
        | None -> true
        | Some s -> ht.ht_step > s in
      let ts_ok =
        ht.ht_ts = 0.
        || ((match min_ts with None -> true | Some lo -> ht.ht_ts >= lo)
            && (match max_ts with None -> true | Some hi -> ht.ht_ts <= hi)) in
      step_ok && ts_ok) turns

let filter_turns_from_floor ~min_ts turns =
  filter_turns_in_window ?min_ts turns

(* Shared red-ink artifact/CLI marker check reused by line_phase_marker and Warden_io.infer_retro_phase. *)
let has_red_ink_marker text =
  Tx.contains text "bp3 red-ink"
  || Tx.contains text "quest.red-ink.json"
  || Tx.contains text "map.red-ink.json"
  || Tx.contains text "quest.2b-reviewed.json"
  || Tx.contains text "drafts/red-ink-"
  || Tx.contains text "--draft red-ink-"
  || Tx.contains text "--draft=red-ink-"

(* Per-step phase inference for standalone --session and retroactive scans (Ticket #36).
   Recognizes AGY draft-desk red-ink sessions, /auto-red-ink, /quest, map.red-ink.json,
   and bp3 red-ink CLI commands while preserving fallback ("standalone" / "init") when no
   markers appear. JSON lines are scoped to user prompts and shell/write tool calls so
   raw toolResult stdout cannot inject false phase transitions. *)
let phase_is_write_tool name =
  match String.lowercase_ascii name with
  | "write_file" | "edit_file" | "write" | "edit" | "multiedit"
  | "notebookedit" | "replace_file_content" | "multi_replace_file_content"
  | "write_to_file" -> true
  | _ -> false

let phase_is_shell_tool name =
  match String.lowercase_ascii name with
  | "run_command" | "bash" | "shell" | "codemode" -> true
  | _ -> false

let json_phase_texts j =
  let open Yojson.Safe.Util in
  let str_opt obj k = match member k obj with `String s -> s | _ -> "" in
  let list_of obj k = match member k obj with `List xs -> xs | _ -> [] in
  let text_blocks blocks =
    List.filter_map (fun b ->
        if str_opt b "type" = "text" then Some (str_opt b "text") else None) blocks in
  let tool_args_if_relevant ~name args_json =
    if phase_is_shell_tool name || phase_is_write_tool name then
      [ Yojson.Safe.to_string args_json ]
    else [] in
  match str_opt j "type" with
  | "USER_INPUT" -> [ str_opt j "content" ]
  | "PLANNER_RESPONSE" ->
      List.concat_map (fun tc ->
          tool_args_if_relevant ~name:(str_opt tc "name") (member "args" tc))
        (list_of j "tool_calls")
  | "user" -> (
      let msg = member "message" j in
      match member "content" msg with
      | `String s -> [ s ]
      | `List blocks -> text_blocks blocks
      | _ -> [])
  | "assistant" ->
      let msg = member "message" j in
      List.concat_map (fun b ->
          if str_opt b "type" = "tool_use" then
            tool_args_if_relevant ~name:(str_opt b "name") (member "input" b)
          else [])
        (list_of msg "content")
  | "message" -> (
      let msg = member "message" j in
      match str_opt msg "role" with
      | "user" -> (
          match member "content" msg with
          | `String s -> [ s ]
          | `List blocks -> text_blocks blocks
          | _ -> [])
      | "assistant" ->
          List.concat_map (fun b ->
              if str_opt b "type" = "toolCall" then
                tool_args_if_relevant ~name:(str_opt b "name") (member "arguments" b)
              else [])
            (list_of msg "content")
      | _ -> [])
  | _ -> []

let line_phase_marker line =
  if has_red_ink_marker line
     || Tx.contains line "/red-ink"
     || Tx.contains line "/auto-red-ink"
  then Some "red-ink"
  else if Tx.contains line "e handoff"
          || Tx.contains line "e grade"
          || Tx.contains line "/induct"
  then Some "induct"
  else if Tx.contains line "feedback.json"
          || Tx.contains line "bp3 release"
          || Tx.contains line "/warden"
  then Some "fin"
  else if Tx.contains line "/quest"
  then Some "init"
  else None

let step_of_transcript_json_raw ~idx j =
  match Tx.int_of "step_index" j with
  | Some s -> s
  | None -> (
      match str_field "type" j with
      | "user" | "assistant" | "message" -> idx + 1
      | _ -> idx)

let infer_session_step_phases text =
  String.split_on_char '\n' text
  |> List.mapi (fun idx raw_line ->
         let ln = String.trim raw_line in
         if ln = "" then None
         else
           match Yojson.Safe.from_string ln with
           | `Assoc _ as j ->
               let texts = json_phase_texts j in
               (match List.find_map line_phase_marker texts with
                | None -> None
                | Some ph -> Some (step_of_transcript_json_raw ~idx j, ph))
           | _ -> None
           | exception Yojson.Json_error _ -> (
               match line_phase_marker ln with
               | None -> None
               | Some ph -> Some (idx + 1, ph)))
  |> List.filter_map Fun.id
  |> List.stable_sort (fun (s1, _) (s2, _) -> Int.compare s1 s2)

let assign_phase_by_step ~step ~markers ~fallback =
  match markers with
  | [] -> fallback
  | (_, first_ph) :: _ ->
      let rec go best = function
        | [] -> best
        | (ms, mph) :: rest ->
            if ms <= step then go mph rest else best in
      go first_ph markers

(* Unified transcript quest-target extractor (Ticket #36 + Ticket #37):
   avoid pulling unrelated parallel sessions that only read another quest's
   quest.json as a style example (read_file) or printed its slug in raw tool
   stdout (git log / bp3 q r). Match user prompts, write/edit tool calls to
   docs/quests/<q>/ or draft desks, or shell commands targeting <q>. *)

type step_marker = {
  sm_step : int;
  sm_quest : string;
}

let is_slug_char c =
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
  || (c >= '0' && c <= '9') || c = '-' || c = '_'

let non_quest_tokens =
  [ "c"; "create"; "r"; "read"; "u"; "update"; "d"; "delete"; "n"; "e";
    "dep"; "approve"; "diagram"; "metrics"; "brief"; "check"; "scratchpad";
    "human-log"; "query"; "start"; "tick"; "advance"; "back"; "resume";
    "status"; "finish"; "list"; "ls"; "wave"; "prepare"; "release";
    "land"; "prune"; "exit"; "all"; "latest"; "quest"; "map"; "red-ink";
    "json"; "table"; "tree"; "help"; "bp3"; "true"; "false"; "null";
    "harness"; "desk"; "worktree"; "config"; "init"; "init-repo";
    "skills"; "db"; "repo"; "ticket"; "pass"; "tool"; "registry"; "log"; "warden"; "hooks"; "icebox" ]

let is_valid_quest_slug s =
  let n = String.length s in
  n >= 1 && s.[0] <> '-'
  && String.for_all is_slug_char s
  && not (List.mem (String.lowercase_ascii s) non_quest_tokens)

let extract_prefixed_slugs ~prefix ~require_trailing_slash s =
  let pn = String.length prefix and sn = String.length s in
  let rec scan i acc =
    if i + pn > sn then List.rev acc
    else if String.sub s i pn = prefix then
      let start = i + pn in
      let rec stop j = if j < sn && is_slug_char s.[j] then stop (j + 1) else j in
      let fin = stop start in
      let slug = String.sub s start (fin - start) in
      let trailing_ok =
        (not require_trailing_slash) || (fin < sn && s.[fin] = '/') in
      let acc' =
        if trailing_ok && is_valid_quest_slug slug then slug :: acc else acc in
      scan (max (i + 1) fin) acc'
    else scan (i + 1) acc in
  scan 0 []

let extract_doc_quest_targets s =
  let raw =
    extract_prefixed_slugs ~prefix:"docs/quests/" ~require_trailing_slash:true s
    @ extract_prefixed_slugs ~prefix:"docs/maps/" ~require_trailing_slash:true s
    @ extract_prefixed_slugs ~prefix:"drafts/red-ink-" ~require_trailing_slash:false s
    @ extract_prefixed_slugs ~prefix:"drafts/quest-" ~require_trailing_slash:false s in
  List.sort_uniq String.compare raw

let tokenize_cmd_words s =
  let is_delim = function
    | ' ' | '\t' | '\n' | '\r' | '"' | '\'' | '\\'
    | ';' | '&' | '|' | '(' | ')' | ',' | '{' | '}' | '[' | ']' -> true
    | _ -> false in
  let n = String.length s in
  let is_escaped_ws i =
    s.[i] = '\\' && i + 1 < n && (s.[i + 1] = 'n' || s.[i + 1] = 'r' || s.[i + 1] = 't') in
  let rec scan i acc =
    if i >= n then List.rev acc
    else if is_escaped_ws i then scan (i + 2) acc
    else if is_delim s.[i] then scan (i + 1) acc
    else
      let rec stop j = if j < n && not (is_delim s.[j]) then stop (j + 1) else j in
      let fin = stop i in
      scan fin (String.sub s i (fin - i) :: acc) in
  scan 0 []

let slug_from_draft_value v =
  let cand =
    match Util.strip_prefix ~prefix:"red-ink-" v with
    | Some s -> Some s
    | None -> Util.strip_prefix ~prefix:"quest-" v in
  match cand with
  | Some s when is_valid_quest_slug s -> Some s
  | _ -> None

let is_bp3_cmd_token tok =
  tok = "bp3" || Filename.basename tok = "bp3"

let is_slash_quest_cmd tok =
  match String.lowercase_ascii tok with
  | "/red-ink" | "/auto-red-ink" | "/quest"
  | "/induct" | "/induct-human-in-loop" | "/induct-map"
  | "/induct-yolo" | "/induct-quest" | "/induct-quest-yolo" | "/warden" -> true
  | _ -> false

let red_ink_target_of_args args =
  let rec find_target_flag = function
    | [] -> None
    | ("--quest" | "--map") :: slug :: _ when is_valid_quest_slug slug -> Some slug
    | tok :: rest ->
        (match Util.strip_prefix ~prefix:"--quest=" tok with
         | Some slug when is_valid_quest_slug slug -> Some slug
         | _ ->
             (match Util.strip_prefix ~prefix:"--map=" tok with
              | Some slug when is_valid_quest_slug slug -> Some slug
              | _ -> find_target_flag rest)) in
  match find_target_flag args with
  | Some _ as hit -> hit
  | None ->
      (match args with
       | slug :: _ when is_valid_quest_slug slug -> Some slug
       | _ -> None)

let extract_cmd_quest_targets ~include_slash s =
  let tokens = tokenize_cmd_words s in
  let add_if_valid slug acc = if is_valid_quest_slug slug then slug :: acc else acc in
  let rec find_map_pos = function
    | [] -> None
    | ("--branch" | "--file" | "--format" | "--quest" | "--commit" | "--wave" | "--reason") :: _ :: tl ->
        find_map_pos tl
    | fl :: tl when String.length fl > 0 && fl.[0] = '-' -> find_map_pos tl
    | slug :: _ when is_valid_quest_slug slug -> Some slug
    | _ -> None in
  let rec walk acc = function
    | [] -> List.sort_uniq String.compare acc
    | ("--quest" | "--map") :: slug :: rest ->
        walk (add_if_valid slug acc) rest
    | "--file" :: path :: rest ->
        walk (extract_doc_quest_targets path @ acc) rest
    | "--draft" :: v :: rest ->
        let acc' = match slug_from_draft_value v with Some slug -> slug :: acc | None -> acc in
        walk acc' rest
    | tok :: "q" :: sub :: slug :: rest
      when is_bp3_cmd_token tok
           && List.mem sub [ "c"; "create"; "r"; "read"; "check"; "d"; "delete" ]
           && is_valid_quest_slug slug ->
        walk (slug :: acc) rest
    | tok :: "q" :: slug :: rest
      when is_bp3_cmd_token tok && is_valid_quest_slug slug ->
        walk (slug :: acc) rest
    | tok :: "map" :: sub :: rest
      when is_bp3_cmd_token tok
           && List.mem sub [ "r"; "read"; "diagram"; "check"; "wave"; "start"; "unlock"; "merged"; "wave-pass"; "cancel" ] ->
        let acc' =
          match find_map_pos rest with
          | Some slug -> slug :: acc
          | None -> acc in
        walk acc' rest
    | tok :: "warden" :: "human-log" :: slug :: rest
      when is_bp3_cmd_token tok && is_valid_quest_slug slug ->
        walk (slug :: acc) rest
    | tok :: "warden" :: slug :: rest
      when is_bp3_cmd_token tok && is_valid_quest_slug slug ->
        walk (slug :: acc) rest
    | tok :: "release" :: slug :: rest
      when is_bp3_cmd_token tok && is_valid_quest_slug slug ->
        walk (slug :: acc) rest
    | tok :: "red-ink" :: verb :: rest
      when is_bp3_cmd_token tok
           && List.mem verb [ "start"; "tick"; "advance"; "back"; "resume"; "status"; "finish" ] ->
        let acc' =
          match red_ink_target_of_args rest with
          | Some slug -> slug :: acc
          | None -> acc in
        walk acc' rest
    | tok :: slug :: rest
      when include_slash && is_slash_quest_cmd tok && is_valid_quest_slug slug ->
        walk (slug :: acc) rest
    | tok :: rest ->
        let acc' =
          match Util.strip_prefix ~prefix:"--quest=" tok with
          | Some slug -> add_if_valid slug acc
          | None ->
              (match Util.strip_prefix ~prefix:"--map=" tok with
               | Some slug -> add_if_valid slug acc
               | None ->
                   (match Option.bind (Util.strip_prefix ~prefix:"--draft=" tok) slug_from_draft_value with
                    | Some slug -> slug :: acc
                    | None -> acc)) in
        walk acc' rest in
  walk [] tokens

let extract_text_quest_targets s =
  List.sort_uniq String.compare
    (extract_doc_quest_targets s @ extract_cmd_quest_targets ~include_slash:true s)

let retro_doc_targets_quest q s =
  Tx.contains s q && List.mem q (extract_doc_quest_targets s)

let retro_cmd_targets_quest q s =
  Tx.contains s q && List.mem q (extract_cmd_quest_targets ~include_slash:false s)

let retro_mentions_quest q s =
  Tx.contains s q && List.mem q (extract_text_quest_targets s)

let retro_is_write_tool name = phase_is_write_tool name

let retro_is_shell_tool name = phase_is_shell_tool name

let extract_tool_quest_targets ~name ~args_text =
  let doc_ts = if retro_is_write_tool name then extract_doc_quest_targets args_text else [] in
  let cmd_ts = if retro_is_shell_tool name then extract_cmd_quest_targets ~include_slash:false args_text else [] in
  List.sort_uniq String.compare (doc_ts @ cmd_ts)

let extract_json_quest_targets j =
  let open Yojson.Safe.Util in
  let str_opt obj k = match member k obj with `String s -> s | _ -> "" in
  let list_of obj k = match member k obj with `List xs -> xs | _ -> [] in
  let text_blocks blocks =
    List.concat_map (fun b ->
        if str_opt b "type" = "text" then extract_text_quest_targets (str_opt b "text")
        else []) blocks in
  let raw =
    match str_opt j "type" with
    | "USER_INPUT" ->
        extract_text_quest_targets (str_opt j "content")
    | "PLANNER_RESPONSE" ->
        List.concat_map (fun tc ->
            let name = str_opt tc "name" in
            let args_text = Yojson.Safe.to_string (member "args" tc) in
            extract_tool_quest_targets ~name ~args_text)
          (list_of j "tool_calls")
    | "user" ->
        let msg = member "message" j in
        (match member "content" msg with
         | `String s -> extract_text_quest_targets s
         | `List blocks -> text_blocks blocks
         | _ -> [])
    | "assistant" ->
        let msg = member "message" j in
        List.concat_map (fun b ->
            if str_opt b "type" = "tool_use" then
              extract_tool_quest_targets ~name:(str_opt b "name")
                ~args_text:(Yojson.Safe.to_string (member "input" b))
            else [])
          (list_of msg "content")
    | "message" ->
        let msg = member "message" j in
        (match str_opt msg "role" with
         | "user" ->
             (match member "content" msg with
              | `String s -> extract_text_quest_targets s
              | `List blocks -> text_blocks blocks
              | _ -> [])
         | "assistant" ->
             List.concat_map (fun b ->
                 if str_opt b "type" = "toolCall" then
                   extract_tool_quest_targets ~name:(str_opt b "name")
                     ~args_text:(Yojson.Safe.to_string (member "arguments" b))
                 else [])
               (list_of msg "content")
         | _ -> [])
    | _ -> [] in
  List.sort_uniq String.compare raw

let extract_line_quest_targets line =
  try
    match Yojson.Safe.from_string line with
    | `Assoc _ as j -> extract_json_quest_targets j
    | _ -> []
  with Yojson.Json_error _ | Yojson.Safe.Util.Type_error _ -> []

let retro_line_targets_quest q line =
  Tx.contains line q && List.mem q (extract_line_quest_targets line)

let step_of_transcript_json ~idx j = step_of_transcript_json_raw ~idx j

let ts_of_transcript_json j =
  let raw =
    match str_field "created_at" j with
    | s when s <> "" -> s
    | _ -> str_field "timestamp" j in
  if raw = "" then None else Tx.seconds raw

let extract_transcript_quest_markers ?full_text text =
  let resolved =
    match full_text with
    | Some _ -> Agy_tx.resolve_agy_lines ?full_text text |> Array.to_list
    | None ->
        String.split_on_char '\n' text
        |> List.mapi (fun idx raw_line ->
               let ln = String.trim raw_line in
               if ln = "" then None
               else
                 try
                   match Yojson.Safe.from_string ln with
                   | `Assoc _ as j -> Some (idx, j)
                   | _ -> None
                 with Yojson.Json_error _ -> None) in
  let (markers_rev, step_ts_rev) =
    List.fold_left (fun (m_acc, ts_acc) item ->
        match item with
        | None -> (m_acc, ts_acc)
        | Some (idx, j) ->
            let step = step_of_transcript_json ~idx j in
            let ts_acc' =
              match ts_of_transcript_json j with
              | Some t -> (step, t) :: ts_acc
              | None -> ts_acc in
            let qs = extract_json_quest_targets j in
            let m_acc' =
              List.fold_left (fun acc q -> { sm_step = step; sm_quest = q } :: acc) m_acc qs in
            (m_acc', ts_acc'))
      ([], []) resolved in
  let markers =
    List.rev markers_rev
    |> List.stable_sort (fun a b -> Int.compare a.sm_step b.sm_step) in
  let step_ts =
    List.rev step_ts_rev
    |> List.stable_sort (fun (s1, _) (s2, _) -> Int.compare s1 s2) in
  (markers, step_ts)

let project_ts_markers_to_steps ~step_ts ts_markers =
  match step_ts with
  | [] -> []
  | _ ->
      let max_step = List.fold_left (fun acc (s, _) -> max acc s) 0 step_ts in
      List.map (fun (quest, ts) ->
          let step =
            match List.find_opt (fun (_, t) -> t >= ts) step_ts with
            | Some (s, _) -> s
            | None -> max_step + 1 in
          { sm_step = step; sm_quest = quest })
        ts_markers
      |> List.stable_sort (fun a b -> Int.compare a.sm_step b.sm_step)

let owner_is_foreign ~in_scope ~(turn : Tx.human_turn) ~next_step (markers : step_marker list) =
  let quests_at step =
    List.filter_map (fun m -> if m.sm_step = step then Some m.sm_quest else None) markers in
  match quests_at turn.ht_step with
  | (_ :: _) as at_step -> not (List.exists in_scope at_step)
  | [] ->
      let resp_opt =
        if turn.ht_source <> "user_input" then None
        else
          let resp =
            List.filter_map (fun m ->
                let after_turn = m.sm_step > turn.ht_step in
                let before_next =
                  match next_step with None -> true | Some ns -> m.sm_step < ns in
                if after_turn && before_next then Some m.sm_quest else None)
              markers in
          if resp = [] then None else Some (not (List.exists in_scope resp)) in
      (match resp_opt with
       | Some is_foreign -> is_foreign
       | None ->
           let prev = List.filter (fun m -> m.sm_step < turn.ht_step) markers in
           (match List.rev prev with
            | [] -> false
            | last :: _ ->
                let at_max =
                  List.filter_map (fun m ->
                      if m.sm_step = last.sm_step then Some m.sm_quest else None)
                    prev in
                not (List.exists in_scope at_max)))

let filter_turns_for_quest_in_session ~quest ?(extra_in_scope = []) ?min_ts ?max_ts ?after_step ~markers turns =
  let in_scope s = s = quest || List.mem s extra_in_scope in
  let sorted_turns =
    List.stable_sort (fun (a : Tx.human_turn) b -> Int.compare a.ht_step b.ht_step) turns in
  let has_foreign = List.exists (fun m -> not (in_scope m.sm_quest)) markers in
  if not has_foreign then
    filter_turns_in_window ?min_ts ?max_ts ?after_step sorted_turns
  else
    let sorted_markers =
      List.stable_sort (fun a b -> Int.compare a.sm_step b.sm_step) markers in
    let rec next_strict_step step = function
      | [] -> None
      | (h : Tx.human_turn) :: rest ->
          if h.ht_step > step then Some h.ht_step else next_strict_step step rest in
    let rec collect acc = function
      | [] -> List.rev acc
      | (t : Tx.human_turn) :: rest ->
          let next_step = next_strict_step t.ht_step rest in
          let step_ok = match after_step with None -> true | Some s -> t.ht_step > s in
          let ts_ok =
            t.ht_ts = 0.
            || ((match min_ts with None -> true | Some lo -> t.ht_ts >= lo)
                && (match max_ts with None -> true | Some hi -> t.ht_ts <= hi)) in
          let keep =
            step_ok && ts_ok
            && not (owner_is_foreign ~in_scope ~turn:t ~next_step sorted_markers) in
          collect (if keep then t :: acc else acc) rest in
    collect [] sorted_turns

(* ---------- Author-window steering bounds (Ticket #100) ---------- *)

let is_induct_slash_tok tok =
  match String.lowercase_ascii tok with
  | "/induct" | "/induct-quest" | "/induct-map"
  | "/induct-yolo" | "/induct-quest-yolo" | "/induct-human-in-loop" -> true
  | _ -> false

let is_planning_slash_tok tok =
  match String.lowercase_ascii tok with
  | "/red-ink" | "/auto-red-ink" | "/quest" -> true
  | _ -> false

let text_has_induct_slash s =
  List.exists is_induct_slash_tok (tokenize_cmd_words s)

let text_has_planning_marker s =
  has_red_ink_marker s
  || List.exists is_planning_slash_tok (tokenize_cmd_words s)

let is_desk_prepare_cmd s =
  let toks = tokenize_cmd_words s in
  let rec has_desk_prepare = function
    | "desk" :: "prepare" :: rest ->
        List.exists (fun t -> t = "--quest" || String.starts_with ~prefix:"--quest=" t) rest
    | _ :: rest -> has_desk_prepare rest
    | [] -> false in
  has_desk_prepare toks || List.mem "--prepare-desk" toks

(* Return earliest quest_sessions "induct" timestamp strictly after the latest
   "init" or "red-ink" planning phase (ignoring registration-time "induct"
   logged by hooks on bp3 q c/r/check before /auto-red-ink). *)
let post_planning_induct_ts (events : quest_session_event list) =
  let latest_planning =
    List.fold_left (fun acc (e : quest_session_event) ->
        if (e.qse_phase = "init" || e.qse_phase = "red-ink") && e.qse_ts > 0 then
          match acc with None -> Some e.qse_ts | Some prev -> Some (max prev e.qse_ts)
        else acc) None events in
  let earliest_induct =
    List.fold_left (fun acc (e : quest_session_event) ->
        let after_plan =
          match latest_planning with
          | None -> true
          | Some p -> e.qse_ts > p in
        if e.qse_phase = "induct" && e.qse_ts > 0 && after_plan then
          match acc with None -> Some e.qse_ts | Some prev -> Some (min prev e.qse_ts)
        else acc) None events in
  Option.map float_of_int earliest_induct

let execution_phase_of_text text =
  if has_red_ink_marker text
     || List.exists (fun t ->
            let l = String.lowercase_ascii t in
            l = "/red-ink" || l = "/auto-red-ink") (tokenize_cmd_words text)
  then Some "red-ink"
  else if text_has_induct_slash text || is_desk_prepare_cmd text
  then Some "induct"
  else if List.exists (fun t -> String.lowercase_ascii t = "/quest") (tokenize_cmd_words text)
  then Some "init"
  else if Tx.contains text "feedback.json"
          || Tx.contains text "bp3 release"
          || List.exists (fun t -> String.lowercase_ascii t = "/warden") (tokenize_cmd_words text)
  then Some "fin"
  else None

(* Strict execution-onset phase scanner for author-window steering bounds:
   anchors "induct" solely on explicit /induct* user commands or
   `harness desk prepare --quest` / `--prepare-desk` (never `e handoff`,
   `e grade`, `q c`, `q r`, or `q check`), using 1-based step alignment. *)
let infer_execution_step_phases ?full_text text =
  let resolved =
    match full_text with
    | Some _ -> Agy_tx.resolve_agy_lines ?full_text text |> Array.to_list
    | None ->
        String.split_on_char '\n' text
        |> List.mapi (fun idx raw_line ->
               let ln = String.trim raw_line in
               if ln = "" then None
               else
                 match Yojson.Safe.from_string ln with
                 | `Assoc _ as j -> Some (idx, j)
                 | _ -> None
                 | exception Yojson.Json_error _ -> None) in
  resolved
  |> List.filter_map (function
         | None -> None
         | Some (idx, j) ->
             let texts = json_phase_texts j in
             match List.find_map execution_phase_of_text texts with
             | None -> None
             | Some ph -> Some (step_of_transcript_json ~idx j, ph))
  |> List.stable_sort (fun (s1, _) (s2, _) -> Int.compare s1 s2)

(* Pure author-window steer filter (Ticket #100): excludes pre-induct planning
   (/auto-red-ink, /red-ink, /quest), /induct kickoff turns (even same-second),
   and unrelated-quest turns while preserving genuine mid-author human steers
   (including legacy direct sessions and sessions that switch quests later). *)
let bound_author_steer_steps ?max_step ~quest ~induct_floor_ts ~step_phases ~markers ~turns raw_steps =
  if raw_steps = [] then []
  else
    let max_raw_step = List.fold_left (fun acc (s, _) -> max acc s) 0 raw_steps in
    let cap = match max_step with Some m -> max m max_raw_step | None -> max_raw_step in
    let quests_at step =
      List.filter_map (fun (m : step_marker) -> if m.sm_step = step then Some m.sm_quest else None) markers in
    let turn_at step =
      List.find_opt (fun (ht : Tx.human_turn) -> ht.ht_step = step) turns in
    let is_pure_induct_turn (ht : Tx.human_turn) =
      text_has_induct_slash ht.ht_human_said
      && not (text_has_planning_marker ht.ht_human_said) in
    let targeted_user =
      List.filter_map (fun (ht : Tx.human_turn) ->
          if ht.ht_step <= cap
             && is_pure_induct_turn ht
             && List.mem quest (extract_text_quest_targets ht.ht_human_said)
          then Some ht.ht_step
          else None) turns in
    let untargeted_user =
      List.filter_map (fun (ht : Tx.human_turn) ->
          if ht.ht_step <= cap
             && is_pure_induct_turn ht
             && extract_text_quest_targets ht.ht_human_said = []
          then Some ht.ht_step
          else None) turns in
    let targeted_phase =
      List.filter_map (fun (s, ph) ->
          if s <= cap && ph = "induct" && List.mem quest (quests_at s) then Some s else None)
        step_phases in
    let untargeted_phase =
      List.filter_map (fun (s, ph) ->
          if s <= cap && ph = "induct" && quests_at s = [] then Some s else None)
        step_phases in
    let kickoff_step =
      match Tx.max_int_opt targeted_user with
      | Some _ as k -> k
      | None -> (
          match Tx.max_int_opt targeted_phase with
          | Some _ as k -> k
          | None -> (
              match Tx.max_int_opt untargeted_user with
              | Some _ as k -> k
              | None -> Tx.max_int_opt untargeted_phase)) in
    let sorted_markers =
      List.stable_sort (fun (a : step_marker) b -> Int.compare a.sm_step b.sm_step) markers in
    let is_directly_foreign step =
      let turn_qs =
        match turn_at step with
        | Some ht -> extract_text_quest_targets ht.ht_human_said
        | None -> [] in
      let own_qs = List.sort_uniq String.compare (quests_at step @ turn_qs) in
      if own_qs <> [] then not (List.mem quest own_qs)
      else if kickoff_step <> None then false
      else
        let prev = List.filter (fun (m : step_marker) -> m.sm_step < step) sorted_markers in
        match List.rev prev with
        | [] -> false
        | last :: _ ->
            let at_max =
              List.filter_map (fun m -> if m.sm_step = last.sm_step then Some m.sm_quest else None) prev in
            not (List.mem quest at_max) in
    let is_planning step ts =
      let turn_plan =
        match turn_at step with
        | Some ht -> text_has_planning_marker ht.ht_human_said
        | None -> false in
      if turn_plan then true
      else if kickoff_step <> None then false
      else
        let after_floor =
          match induct_floor_ts with
          | Some floor -> ts > floor
          | None -> false in
        if after_floor then false
        else
          match assign_phase_by_step ~step ~markers:step_phases ~fallback:"" with
          | "red-ink" | "init" -> true
          | _ -> false in
    List.filter (fun (step, ts) ->
        let after_onset =
          match kickoff_step with
          | Some k -> step > k
          | None -> (
              match induct_floor_ts with
              | Some floor -> ts > floor
              | None -> true) in
        after_onset
        && not (is_planning step ts)
        && not (is_directly_foreign step))
      raw_steps

(* Ticket #49: Pure output-layer secret redaction for human-log.
   Sanitizes explicit secret-shaped URLs and tokens before JSON serialization
   and table clipping without mutating raw transcripts on disk. *)
let is_secret_ident_char c =
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
  || (c >= '0' && c <= '9') || c = '_' || c = '-'

let re_discord_webhook =
  Str.regexp_case_fold
    "https://\\(ptb\\.\\|canary\\.\\)?discord\\(app\\)?\\.com/api/\\(v[0-9]+/\\)?webhooks/[0-9]+/[^ \t\r\n\"'<>()]+"

let re_slack_webhook =
  Str.regexp_case_fold
    "https://hooks\\.slack\\.com/services/[A-Za-z0-9]+/[A-Za-z0-9]+/[A-Za-z0-9]+"

let re_url_userinfo =
  Str.regexp_case_fold
    "\\(https?://\\)[^ \t\r\n:/@\"'<>]+:[^ \t\r\n/@\"'<>]+@"

let re_sensitive_query =
  Str.regexp_case_fold
    "\\([?&]\\(access_token\\|api_key\\|apikey\\|password\\|secret\\|token\\|key\\)=\\)[^ \t\r\n&\"'<>#]+"

let re_bearer_tok =
  Str.regexp_case_fold
    "Bearer[ \t]+\\([^ \t\r\n\"'<>]+\\)"

let re_known_prefix_tok =
  Str.regexp
    "\\(sk-[A-Za-z0-9_-]+\\|ghp_[A-Za-z0-9]+\\|gho_[A-Za-z0-9]+\\|github_pat_[A-Za-z0-9_]+\\|xox[baprs]-[A-Za-z0-9-]+\\|AIza[A-Za-z0-9_-]+\\|AKIA[0-9A-Z]+\\)"

let is_known_secret_token tok =
  let len = String.length tok in
  if String.starts_with ~prefix:"sk-" tok then len >= 19
  else if String.starts_with ~prefix:"ghp_" tok then len >= 24
  else if String.starts_with ~prefix:"gho_" tok then len >= 24
  else if String.starts_with ~prefix:"github_pat_" tok then len >= 31
  else if String.starts_with ~prefix:"xox" tok then len >= 15
  else if String.starts_with ~prefix:"AIza" tok then len >= 24
  else if String.starts_with ~prefix:"AKIA" tok then len = 20
  else false

let redact_secrets s =
  let s = Str.global_replace re_discord_webhook "https://discord.com/api/webhooks/[REDACTED]" s in
  let s = Str.global_replace re_slack_webhook "https://hooks.slack.com/services/[REDACTED]" s in
  let s = Str.global_replace re_url_userinfo "\\1[REDACTED]@" s in
  let s = Str.global_replace re_sensitive_query "\\1[REDACTED]" s in
  let s =
    Str.global_substitute re_bearer_tok
      (fun full ->
        let tok = Str.matched_group 1 full in
        if String.length tok >= 12 then "Bearer [REDACTED]"
        else Str.matched_string full)
      s in
  Str.global_substitute re_known_prefix_tok
    (fun full ->
      let start = Str.match_beginning () in
      let m = Str.matched_string full in
      let at_boundary = start = 0 || not (is_secret_ident_char full.[start - 1]) in
      if at_boundary && is_known_secret_token m then "[REDACTED]" else m)
    s

let build_human_log ?phase ?(limit = 200) raw =
  let cap = max 1 limit in
  let sorted =
    List.stable_sort (fun a b ->
        let c = Float.compare a.i_ts b.i_ts in
        if c <> 0 then c else
        let c = String.compare a.i_session_id b.i_session_id in
        if c <> 0 then c else
        let c = compare a.i_step b.i_step in
        if c <> 0 then c else String.compare a.i_source b.i_source) raw in
  let seen = Hashtbl.create 32 in
  let deduped = List.filter (fun it ->
      let k = (it.i_session_id, it.i_step, it.i_source) in
      if Hashtbl.mem seen k then false
      else (Hashtbl.replace seen k (); true)) sorted in
  let filtered = match phase with
    | None -> deduped
    | Some p -> List.filter (fun it -> it.i_phase = p) deduped in
  let rec take n acc = function
    | [] -> (List.rev acc, false)
    | _ when n <= 0 -> (List.rev acc, true)
    | x :: xs -> take (n - 1) (x :: acc) xs in
  let (kept, truncated) = take cap [] filtered in
  let sanitized =
    List.map
      (fun it ->
        { it with
          i_agent_asked = redact_secrets it.i_agent_asked;
          i_human_said = redact_secrets it.i_human_said })
      kept in
  (sanitized, truncated)

let interaction_to_json it =
  `Assoc [
    ("phase", `String it.i_phase);
    ("session_id", `String it.i_session_id);
    ("harness", `String it.i_harness);
    ("step", `Int it.i_step);
    ("ts", `String it.i_iso);
    ("source", `String it.i_source);
    ("agent_asked", `String it.i_agent_asked);
    ("human_said", `String it.i_human_said);
    ("nearby_edges", `List (List.map (fun e -> `String e) it.i_nearby_edges));
  ]

let human_log_to_json ?(warnings = []) ~scope ~target ~sessions ~interactions ~truncated () =
  let id_field =
    if scope = "session" then ("session_id", `String target)
    else if scope = "map" then ("map", `String target)
    else ("quest", `String target) in
  let ws = Metrics_io.dedup_warnings warnings in
  let warnings_field =
    if ws = [] then []
    else [ ("warnings", `List (List.map Metrics_io.transcript_warning_to_json ws)) ] in
  `Assoc ([
    ("ok", `Bool true);
    ("scope", `String scope);
    id_field;
    ("sessions", `List (List.map (fun s -> `String s) sessions));
    ("interactions", `List (List.map interaction_to_json interactions));
    ("truncated", `Bool truncated);
  ] @ warnings_field)

let short_sid s = if String.length s > 8 then String.sub s 0 8 else s

let human_log_to_table ?(warnings = []) ~scope ~target ~interactions ~truncated () =
  let warn_lines = format_warning_lines warnings in
  let body =
    if interactions = [] then
      Printf.sprintf "human-log (%s %s): 0 interactions\n" scope target
    else
      let rows = List.map (fun it ->
          [ it.i_phase; short_sid it.i_session_id; string_of_int it.i_step;
            it.i_source; Tx.clip ~max_chars:100 it.i_human_said ]) interactions in
      let hdr = [ "PHASE"; "SESSION"; "STEP"; "SOURCE"; "HUMAN SAID" ] in
      let table = Db.format_table hdr rows in
      if truncated then
        let hint = match List.rev interactions with
          | last :: _ -> Printf.sprintf "(truncated; pass --limit N or --after-step %d for more)\n" last.i_step
          | [] -> "(truncated; pass --limit N for more)\n" in
        table ^ hint
      else table in
  body ^ warn_lines

let query_step_to_json (qs : Tx.query_step) =
  `Assoc [
    ("step", `Int qs.qs_step);
    ("ts", `String qs.qs_ts);
    ("role", `String qs.qs_role);
    ("text", `String qs.qs_text);
  ]

let query_to_json ?(warnings = []) ~session_id ~harness ~around ~window ~steps () =
  let ws = Metrics_io.dedup_warnings warnings in
  let warnings_field =
    if ws = [] then []
    else [ ("warnings", `List (List.map Metrics_io.transcript_warning_to_json ws)) ] in
  `Assoc ([
    ("ok", `Bool true);
    ("session_id", `String session_id);
    ("harness", `String harness);
    ("around", `Int around);
    ("window", `Int window);
    ("steps", `List (List.map query_step_to_json steps));
  ] @ warnings_field)

let query_to_table ?(warnings = []) ~session_id ~harness ~around ~window ~steps () =
  let header = Printf.sprintf "query %s (%s) around #%d (+/-%d): %d step(s)\n"
      session_id harness around window (List.length steps) in
  let lines = List.map (fun (qs : Tx.query_step) ->
      Printf.sprintf "#%d [%s] %s" qs.qs_step qs.qs_role (Tx.clip ~max_chars:200 qs.qs_text)) steps in
  let body = if lines = [] then header else header ^ String.concat "\n" lines ^ "\n" in
  body ^ format_warning_lines warnings
