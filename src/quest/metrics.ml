(* Metric collectors (metric-collectors sink.1): the sample shape,
   the registry that names one owning collector per metric, and the
   pure checks every write goes through. No IO here: Metrics_io reads
   and writes the sink, Claude_tx reads transcripts. *)

type kind = Hook | Scraper | Deriver
type agg = Sum | Max | Last

(* A collector writes (or, for a deriver, computes) the metrics it
   owns; no metric has two owners, so no number has two sources. *)
type collector = { c_name : string; c_kind : kind }

let grade_transcripts = { c_name = "grade-transcripts"; c_kind = Scraper }
let author_window = { c_name = "author-window"; c_kind = Scraper }
let node_cost = { c_name = "node-cost"; c_kind = Deriver }
let collectors = [ grade_transcripts; author_window; node_cost ]

type row = { name : string; unit_ : string; agg : agg; owner : collector }

let tokens = [ "tokens_in"; "tokens_out"; "tokens_cache_read"; "tokens_cache_write" ]
let grade_role_prefix = "grade.role."
let grade_role_metric role = grade_role_prefix ^ role
let is_grade_role_metric m = String.starts_with ~prefix:grade_role_prefix m
let role_of_grade_role_metric m =
  if is_grade_role_metric m then
    let n = String.length grade_role_prefix in
    Some (String.sub m n (String.length m - n))
  else None

let rows owner prefix specs =
  List.map (fun (f, unit_, agg) -> { name = prefix ^ "." ^ f; unit_; agg; owner }) specs

let registry =
  rows grade_transcripts "grade"
    ([ ("wall_s", "s", Sum); ("active_s", "s", Sum); ("tool_calls", "count", Sum); ("context_end", "tokens", Max);
       ("tool_s", "s", Sum); ("tool_errors", "count", Sum); ("turns", "count", Sum); ("roles", "count", Max) ]
     @ List.map (fun r -> ("role." ^ r, "count", Max)) Backpack.valid_grade_roles
     @ List.map (fun t -> (t, "tokens", Sum)) tokens)
  @ rows author_window "author"
      ([ ("tool_calls", "count", Sum); ("wall_s", "s", Sum); ("active_s", "s", Sum);
         ("tool_s", "s", Sum); ("tool_errors", "count", Sum); ("turns", "count", Sum) ]
       @ List.map (fun t -> (t, "tokens", Sum)) tokens)
  @ rows node_cost "cycle" [ ("todo_s", "s", Last); ("handed_off_s", "s", Last); ("blocked_s", "s", Last) ]

let find name = List.find_opt (fun r -> r.name = name) registry

(* One number about one thing. No free-text field: transcripts hold
   prompts, and node state branches get pushed (quest.json R4). *)
type sample = {
  metric : string; quest : string; node : string; cycle : int;
  run : string;     (* claude:<sessionId>/<agentId> | claude:<sessionId> *)
  model : string;
  value : float;
  at : string;      (* ISO 8601 UTC, end of the measured thing *)
  source : string;  (* the owning collector's name *)
}

let id_ok s =
  s <> "" && String.length s <= 200
  && String.for_all (function
       | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' | '.' | ':' | '/' -> true
       | _ -> false) s

(* Str's $ also matches before a newline, so a full match is checked by
   its end position, never by $. *)
let ts_re = Str.regexp
    "[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]\\(\\.[0-9]+\\)?Z"
let ts_ok s = Str.string_match ts_re s 0 && Str.match_end () = String.length s

(* A model is a closed shape, not an id: an exact allowed short name or a known
   family's prefix then lowercase [a-z0-9.-] (with optional trailing "[1m]"
   context-tier marker), or the scraper's own "unknown" / "other".
   Anything else (whitespace, "/", free text) is rejected (quest.json R4;
   Ticket #105). *)
let exact_models = [ "neon"; "carbon"; "astra" ]
let model_families = [ "claude-"; "gpt-"; "gemini-"; "grok-"; "neon-"; "carbon-"; "astra-" ]
let model_ok m =
  m = "unknown" || m = "other"
  || (String.length m <= 64
      &&
      let base =
        if String.ends_with ~suffix:"[1m]" m then
          String.sub m 0 (String.length m - 4)
        else m in
      List.mem base exact_models
      || List.exists (fun p ->
             let n = String.length p in
             String.length base > n && String.starts_with ~prefix:p base
             && String.for_all (function 'a' .. 'z' | '0' .. '9' | '.' | '-' -> true | _ -> false)
                  (String.sub base n (String.length base - n))) model_families)

(* Error is (code, detail); Metrics_io raises it as a verdict. *)
let validate s =
  match find s.metric with
  | None -> Error ("E_METRIC_UNKNOWN", s.metric)
  | Some r when r.owner.c_kind = Deriver -> Error ("E_METRIC_DERIVED", s.metric)
  | Some r when r.owner.c_name <> s.source -> Error ("E_METRIC_OWNER", s.metric ^ " is owned by " ^ r.owner.c_name)
  | Some _ ->
      if not (Float.is_finite s.value) || s.value < 0. then Error ("E_METRIC_VALUE", "value")
      else if s.cycle < 1 then Error ("E_METRIC_VALUE", "cycle")
      else if not (List.for_all id_ok [ s.quest; s.node; s.run ]) then Error ("E_METRIC_VALUE", "ids")
      else if not (model_ok s.model) then Error ("E_METRIC_VALUE", "model")
      else if not (ts_ok s.at) then Error ("E_METRIC_VALUE", "at")
      else Ok ()

(* Two samples with one key measure the same thing: the sink keeps
   the first and skips the rest, so re-running a collector is safe. *)
let key s = String.concat "|" [ s.metric; s.node; string_of_int s.cycle; s.run ]

let dedupe ~existing batch =
  let seen = Hashtbl.create 64 in
  List.iter (fun s -> Hashtbl.replace seen (key s) ()) existing;
  let fresh = List.filter (fun s ->
      if Hashtbl.mem seen (key s) then false else (Hashtbl.replace seen (key s) (); true)) batch in
  (fresh, List.length batch - List.length fresh)

(* Reconcile incoming grade.* samples per (node, cycle) against existing samples:
   if a cycle already has grade.* rows, replace them when the new scrape recovers
   strictly more verified specialist roles (grade.roles), or when existing rows
   lack grade.role.* and the new batch supplies grade.role.* without losing roles
   (backfill for legacy rows); otherwise skip so partial re-scrapes under a
   different primary run_id never double-count tokens. *)
let plan_grade_upsert ~existing batch =
  let is_grade (s : sample) = String.starts_with ~prefix:"grade." s.metric in
  let has_role_sample samples =
    List.exists (fun (s : sample) -> is_grade_role_metric s.metric) samples in
  let grade_batch, other_batch = List.partition is_grade batch in
  let roles_in_cycle samples c =
    List.fold_left (fun acc (s : sample) ->
        if s.cycle = c && s.metric = "grade.roles" then
          max acc (int_of_float (Float.round s.value))
        else acc) 1 samples in
  let existing_grade = List.filter is_grade existing in
  let cycles =
    List.sort_uniq Int.compare (List.map (fun (s : sample) -> s.cycle) grade_batch) in
  let to_insert_grade, pre_skipped, replace_cycles =
    List.fold_left (fun (ins_acc, skip_acc, rep_acc) c ->
        let batch_c = List.filter (fun (s : sample) -> s.cycle = c) grade_batch in
        let exist_c = List.filter (fun (s : sample) -> s.cycle = c) existing_grade in
        if exist_c = [] then
          (ins_acc @ batch_c, skip_acc, rep_acc)
        else
          let r_old = roles_in_cycle exist_c c in
          let r_new = roles_in_cycle batch_c c in
          let backfill =
            (not (has_role_sample exist_c)) && has_role_sample batch_c && r_new >= r_old in
          if r_new > r_old || backfill then
            (ins_acc @ batch_c, skip_acc, c :: rep_acc)
          else
            (ins_acc, skip_acc + List.length batch_c, rep_acc))
      ([], 0, []) cycles in
  (to_insert_grade @ other_batch, pre_skipped, List.rev replace_cycles)

let to_json s =
  `Assoc [ ("metric", `String s.metric); ("quest", `String s.quest); ("node", `String s.node);
           ("cycle", `Int s.cycle); ("run", `String s.run); ("model", `String s.model);
           ("value", `Float s.value); ("at", `String s.at); ("source", `String s.source) ]

let of_json j =
  let open Yojson.Safe.Util in
  try
    let num = match member "value" j with `Int i -> float_of_int i | `Float f -> f | _ -> raise Exit in
    Some { metric = to_string (member "metric" j); quest = to_string (member "quest" j);
           node = to_string (member "node" j); cycle = to_int (member "cycle" j);
           run = to_string (member "run" j); model = to_string (member "model" j);
           value = num; at = to_string (member "at" j); source = to_string (member "source" j) }
  with _ -> None

let of_text text =
  String.split_on_char '\n' text
  |> List.filter_map (fun l ->
         if String.trim l = "" then None
         else try of_json (Yojson.Safe.from_string l) with _ -> None)

let to_text samples =
  String.concat "" (List.map (fun s -> Yojson.Safe.to_string (to_json s) ^ "\n") samples)

(* ---------- ledger edges, as the collectors join them ---------- *)

type edge = {
  e_ts : string;
  e_edge : string;
  e_cycle : int;
  e_commit : string option;
  e_to : string;
  e_decider : string;
  e_mechanical : bool;
  e_session_id : string option;
  e_skip_verify : Store.skip_verify_audit option;
}

(* Edge and state names fold as the engine folds them (Store), so the
   deriver below sees the ledger the rollup sees. *)
let edges_of_text text =
  String.split_on_char '\n' text
  |> List.filter_map (fun l ->
         if String.trim l = "" then None
         else
           try
             let j = Yojson.Safe.from_string l in
             let open Yojson.Safe.Util in
             let e_edge = Store.fold_edge (to_string (member "edge" j)) in
             let e_mechanical =
               e_edge = "grade"
               && member "verdict" j = `String "needs_fix"
               && member "fix_class" j = `String "mechanical" in
             let e_session_id =
               match to_string_option (member "session_id" j) with
               | Some s when String.trim s <> "" -> Some (String.trim s)
               | _ -> None in
             Some { e_ts = to_string (member "ts" j); e_edge;
                    e_cycle = (match member "cycle" j with `Int c -> c | _ -> 1);
                    e_commit = to_string_option (member "commit" j);
                    e_to = (match member "to" j with `String s -> Store.fold_state_name s | _ -> "");
                    e_decider = (match member "decider" j with `String s -> s | _ -> "");
                    e_mechanical;
                    e_session_id;
                    e_skip_verify = Store.skip_verify_audit_of_json j }
           with Yojson.Json_error _ | Yojson.Safe.Util.Type_error _ -> None)

let role_rank = function
  | "correctness" -> (0, "")
  | "craft" -> (1, "")
  | "red-chair" -> (2, "")
  | r -> (3, r)

let sort_roles roles =
  List.sort_uniq (fun a b -> compare (role_rank a) (role_rank b)) roles

(* Whether the grade immediately preceding [cycle] was a mechanical needs_fix.
   Matches main.ml's c2+ mechanical_delta dispatch rule for any cycle. *)
let prev_grade_mechanical ~edges ~cycle =
  if cycle < 2 then false
  else
    let rec go last_mech = function
      | [] -> last_mech
      | e :: _ when e.e_edge = "handoff" && e.e_cycle = cycle -> last_mech
      | e :: rest when e.e_edge = "grade" -> go e.e_mechanical rest
      | _ :: rest -> go last_mech rest in
    go false edges

(* Single pure per-cycle lane/roster resolver shared by main.ml, metrics_io.ml,
   and warden.ml (Ticket #108). *)
let expected_lane_for_cycle ~explicit_lane ~prev_mechanical =
  if prev_mechanical then Some "mechanical_delta"
  else explicit_lane

let expected_roles_for_cycle ~graders ~explicit_lane ~prev_mechanical =
  match expected_lane_for_cycle ~explicit_lane ~prev_mechanical with
  | None -> []
  | Some lane ->
      Backpack.graders_for_lane ~graders lane
      |> List.map (fun (r, _) -> Backpack.grade_role_to_string r)
      |> sort_roles

type cycle_coverage = {
  cc_expected : string list;
  cc_measured : string list;
  cc_missing : string list;
  cc_complete : bool;
}

let cycle_coverage ~expected ~samples ~cycle =
  let expected = sort_roles expected in
  let in_c = List.filter (fun (s : sample) -> s.cycle = cycle) samples in
  let explicit_measured =
    in_c
    |> List.filter_map (fun (s : sample) ->
           if s.value >= 1. then role_of_grade_role_metric s.metric else None)
    |> sort_roles in
  let has_grade =
    List.exists (fun (s : sample) ->
        String.starts_with ~prefix:"grade." s.metric && not (is_grade_role_metric s.metric)) in_c in
  let grade_roles_opt =
    List.fold_left (fun acc (s : sample) ->
        if s.metric = "grade.roles" && s.value >= 1. then
          let n = int_of_float (Float.round s.value) in
          Some (match acc with None -> n | Some prev -> max prev n)
        else acc) None in_c in
  let measured =
    if explicit_measured <> [] then explicit_measured
    else if has_grade && expected <> [] then
      let legacy_roles = Option.value grade_roles_opt ~default:1 in
      if legacy_roles >= List.length expected then expected else []
    else [] in
  let missing = List.filter (fun r -> not (List.mem r measured)) expected in
  { cc_expected = expected; cc_measured = measured; cc_missing = missing; cc_complete = (missing = []) }

let cycle_coverage_to_json cc =
  `Assoc [
    ("expected_roles", `List (List.map (fun s -> `String s) cc.cc_expected));
    ("measured_roles", `List (List.map (fun s -> `String s) cc.cc_measured));
    ("missing_roles", `List (List.map (fun s -> `String s) cc.cc_missing));
    ("complete", `Bool cc.cc_complete);
  ]


(* One grade and the handoff it judged. A needs_fix grade line carries
   the next cycle's number, so the cycle is the handoff's. *)
type grade_span = { g_cycle : int; g_commit : string; handed_at : string; graded_at : string }

let grade_spans edges =
  let rec go last acc = function
    | [] -> List.rev acc
    | e :: rest when e.e_edge = "handoff" -> go (Some e) acc rest
    | e :: rest when e.e_edge = "grade" ->
        (match last with
         | Some h ->
             let commit = match h.e_commit with Some c -> c | None -> "" in
             go None ({ g_cycle = h.e_cycle; g_commit = commit; handed_at = h.e_ts; graded_at = e.e_ts } :: acc) rest
         | None -> go None acc rest)
    | _ :: rest -> go last acc rest in
  go None [] edges

(* One handoff's author window (scrape.2 + warden P1): from the quest's
   previous authoring boundary to the handoff. A resume is skipped as a
   start (owner gate), and other nodes' grade/land casts are skipped so
   pipelined authoring while a prior node grades in the background is not
   sliced off when the prior node's verdict is cast right before handoff.
   Same-node grade edges (needs_fix bounces) remain boundaries. *)
type author_span = {
  a_cycle : int;
  a_commit : string;
  a_from : string;
  a_upto : string;
  a_session_id : string option;
}

let author_spans ~node all =
  List.filter_map (fun (n, e) ->
      if n <> node || e.e_edge <> "handoff" then None
      else
        let from = List.fold_left (fun acc (m, x) ->
            let skip =
              x.e_edge = "resume"
              || (m <> node && (x.e_edge = "grade" || x.e_edge = "land")) in
            if (not skip) && x.e_ts < e.e_ts && x.e_ts > acc then x.e_ts else acc) "" all in
        Some { a_cycle = e.e_cycle; a_commit = Option.value e.e_commit ~default:"";
               a_from = (if from = "" then e.e_ts else from); a_upto = e.e_ts;
               a_session_id = e.e_session_id }) all

(* What one scrape did to one node. Every grade lands in exactly one
   outcome bucket (checked, unchecked, self_checked, ambiguous,
   mismatched, owner): self_checked is a pi grade that agreed with
   itself (Pi_tx.self_checks), never with a separate report,
   and every handoff in one (authored, author_missing,
   author_ambiguous, author_bad_usage); written and skipped count
   samples; skipped_lines counts transcript lines the reader could not
   use (never read as 0). author_bad_usage is the author side of
   mismatched: a window holding a usage-less line writes nothing. *)
type role_claimant = {
  rc_session : string option;
  rc_attempt : int option;
  rc_status : string;    (* "verified" | "empty_verdict" | "transport_failed" | "mismatched" *)
  rc_reason : string option;
  rc_digest : string option;
  rc_expected_digest : string option;
  rc_expected_digest_source : string option;
  rc_observed_digest : string option;
  rc_observed_digest_source : string option;
  rc_step : int option;
  rc_tool_call_id : string option;
}

type role_join = {
  rj_cycle : int;
  rj_role : string;
  rj_status : string;    (* "unmeasured" | "ambiguous" | "mismatched" | "empty_verdict" | "transport_failed" *)
  rj_claimants : int;
  rj_reason : string option;
  rj_attempt : int option;
  rj_digest : string option;
  rj_session : string option;
  rj_step : int option;
  rj_tool_call_id : string option;
  rj_claimant_status : string option;
  rj_expected_digest : string option;
  rj_expected_digest_source : string option;
  rj_observed_digest : string option;
  rj_observed_digest_source : string option;
  rj_claimant_details : role_claimant list;
}

let mk_role_join ~cycle ~role ~status ~claimants
    ?reason ?attempt ?digest ?session ?step ?tool_call_id
    ?claimant_status ?expected_digest ?expected_digest_source
    ?observed_digest ?observed_digest_source ?(claimant_details = []) () =
  {
    rj_cycle = cycle;
    rj_role = role;
    rj_status = status;
    rj_claimants = claimants;
    rj_reason = reason;
    rj_attempt = attempt;
    rj_digest = digest;
    rj_session = session;
    rj_step = step;
    rj_tool_call_id = tool_call_id;
    rj_claimant_status = claimant_status;
    rj_expected_digest = expected_digest;
    rj_expected_digest_source = expected_digest_source;
    rj_observed_digest = observed_digest;
    rj_observed_digest_source = observed_digest_source;
    rj_claimant_details = claimant_details;
  }

type author_join = {
  aj_cycle : int;
  aj_status : string;    (* "missing" | "ambiguous" | "bad_usage" *)
  aj_reason : string option;  (* "session_not_found" | "time_window" | "empty_window" | "unbound" *)
  aj_claimants : int;
  aj_session : string option;
}

type tally = {
  grades : int; checked : int; unchecked : int; self_checked : int; ambiguous : int;
  mismatched : int; owner_graded : int; written : int; skipped : int;
  skipped_lines : int;
  handoffs : int; authored : int; author_missing : int; author_ambiguous : int;
  author_bad_usage : int;
  brief_verbatim : int; brief_edited : int;   (* brief.2: beside the buckets, never one of them *)
  role_joins : role_join list;                (* orthogonal per-role diagnostics, serialized only when non-empty *)
  author_joins : author_join list;            (* orthogonal per-handoff author diagnostics, serialized only when non-empty *)
}

let zero = { grades = 0; checked = 0; unchecked = 0; self_checked = 0; ambiguous = 0;
             mismatched = 0; owner_graded = 0; written = 0; skipped = 0; skipped_lines = 0;
             handoffs = 0; authored = 0; author_missing = 0; author_ambiguous = 0;
             author_bad_usage = 0; brief_verbatim = 0; brief_edited = 0; role_joins = [];
             author_joins = [] }

let buckets_add_up t =
  t.checked + t.unchecked + t.self_checked + t.ambiguous + t.mismatched + t.owner_graded = t.grades
  && t.authored + t.author_missing + t.author_ambiguous + t.author_bad_usage = t.handoffs

let opt_str k = function Some v when v <> "" -> [ (k, `String v) ] | _ -> []
let opt_int k = function Some n -> [ (k, `Int n) ] | None -> []

let role_claimant_to_json rc =
  `Assoc (
    [ ("status", `String rc.rc_status) ]
    @ opt_str "session_id" rc.rc_session
    @ opt_int "attempt" rc.rc_attempt
    @ opt_str "reason" rc.rc_reason
    @ opt_str "digest" rc.rc_digest
    @ opt_str "expected_digest" rc.rc_expected_digest
    @ opt_str "expected_digest_source" rc.rc_expected_digest_source
    @ opt_str "observed_digest" rc.rc_observed_digest
    @ opt_str "observed_digest_source" rc.rc_observed_digest_source
    @ opt_int "step" rc.rc_step
    @ opt_str "tool_call_id" rc.rc_tool_call_id)

let role_join_to_json rj =
  let details_field =
    if rj.rj_claimant_details = [] then []
    else [ ("claimant_details", `List (List.map role_claimant_to_json rj.rj_claimant_details)) ] in
  `Assoc (
    [ ("cycle", `Int rj.rj_cycle);
      ("role", `String rj.rj_role);
      ("status", `String rj.rj_status);
      ("claimants", `Int rj.rj_claimants) ]
    @ opt_str "claimant_status" rj.rj_claimant_status
    @ opt_str "reason" rj.rj_reason
    @ opt_int "attempt" rj.rj_attempt
    @ opt_str "digest" rj.rj_digest
    @ opt_str "expected_digest" rj.rj_expected_digest
    @ opt_str "expected_digest_source" rj.rj_expected_digest_source
    @ opt_str "observed_digest" rj.rj_observed_digest
    @ opt_str "observed_digest_source" rj.rj_observed_digest_source
    @ opt_str "session_id" rj.rj_session
    @ opt_int "step" rj.rj_step
    @ opt_str "tool_call_id" rj.rj_tool_call_id
    @ details_field)

let author_join_to_json aj =
  `Assoc (
    [ ("cycle", `Int aj.aj_cycle);
      ("status", `String aj.aj_status);
      ("claimants", `Int aj.aj_claimants) ]
    @ opt_str "reason" aj.aj_reason
    @ opt_str "session_id" aj.aj_session)

let tally_json t =
  let role_joins_field =
    if t.role_joins = [] then []
    else [ ("role_joins", `List (List.map role_join_to_json t.role_joins)) ] in
  let author_joins_field =
    if t.author_joins = [] then []
    else [ ("author_joins", `List (List.map author_join_to_json t.author_joins)) ] in
  `Assoc ([ ("grades", `Int t.grades); ("checked", `Int t.checked); ("unchecked", `Int t.unchecked);
            ("self_checked", `Int t.self_checked);
            ("ambiguous", `Int t.ambiguous); ("mismatched", `Int t.mismatched);
            ("owner", `Int t.owner_graded); ("written", `Int t.written); ("skipped", `Int t.skipped);
            ("skipped_lines", `Int t.skipped_lines);
            ("handoffs", `Int t.handoffs); ("authored", `Int t.authored);
            ("author_missing", `Int t.author_missing); ("author_ambiguous", `Int t.author_ambiguous);
            ("author_bad_usage", `Int t.author_bad_usage);
            ("brief_verbatim", `Int t.brief_verbatim); ("brief_edited", `Int t.brief_edited) ]
          @ role_joins_field
          @ author_joins_field)

(* ---------- the node-cost deriver (derive.1) ---------- *)

(* Seconds in each state, per cycle: the interval between two edges
   that move state belongs to the state the first moved into and to
   that edge's cycle (a needs_fix grade line already carries the next
   cycle, so its todo interval lands there). These are the intervals
   bp3 q r sums into timing.dwell_s, so per-cycle sums equal it. *)
let cycle_dwell edges =
  let moves = List.filter_map (fun e ->
      match Store.ts_epoch e.e_ts with Some t when e.e_to <> "" -> Some (t, e) | _ -> None) edges in
  let tbl = Hashtbl.create 8 in
  let rec go = function
    | (t0, a) :: ((t1, _) :: _ as rest) ->
        let k = (a.e_cycle, a.e_to) in
        Hashtbl.replace tbl k ((try Hashtbl.find tbl k with Not_found -> 0) + (t1 - t0));
        go rest
    | _ -> () in
  go moves;
  List.sort compare (Hashtbl.fold (fun (c, st) s acc -> (c, st, s) :: acc) tbl [])

(* Intervals [block_ts, exit_ts) where a node sat in the blocked state,
   so author.wall_s can subtract owner-wait dwell without altering
   author_spans transcript boundaries (Ticket #133). *)
let blocked_intervals (edges : edge list) : (float * float) list =
  let timed =
    List.filter_map (fun (e : edge) ->
        match Tx.seconds e.e_ts with
        | Some t -> Some (t, e)
        | None -> None) edges in
  let rec go opened acc = function
    | [] -> Tx.merge (List.rev acc)
    | (t, e) :: rest ->
        let enters_block = e.e_to = "blocked" || e.e_edge = "block" in
        let exits_block =
          (e.e_to <> "" && e.e_to <> "blocked")
          || e.e_edge = "resume" || e.e_edge = "delete" in
        (match opened with
         | None ->
             if enters_block then go (Some t) acc rest
             else go None acc rest
         | Some t0 ->
             if enters_block then go (Some t0) acc rest
             else if exits_block then
               let acc = if t > t0 then (t0, t) :: acc else acc in
               go None acc rest
             else go (Some t0) acc rest) in
  go None [] timed

let subtract_blocked_s ~blocked ~from ~upto =
  let raw = Float.max 0. (upto -. from) in
  if blocked = [] || upto <= from then raw
  else
    let overlap = Tx.measure (Tx.inter blocked [ (from, upto) ]) in
    Float.max 0. (Tx.ms (raw -. overlap))

(* The deriver's samples: cycle.todo_s, cycle.handed_off_s, and cycle.blocked_s
   per cycle the node spent time in. Computed on read, never written (a
   Deriver's metrics refuse writes). *)
let derive_timing ~quest ~node edges =
  let d = cycle_dwell edges in
  let cycles = List.sort_uniq compare (List.map (fun (c, _, _) -> c) d) in
  let last_ts = match List.rev edges with e :: _ -> e.e_ts | [] -> "1970-01-01T00:00:00Z" in
  List.concat_map (fun c ->
      List.map (fun st ->
          let secs = List.fold_left (fun acc (c', st', s) -> if c' = c && st' = st then acc + s else acc) 0 d in
          { metric = "cycle." ^ st ^ "_s"; quest; node; cycle = c; run = "ledger"; model = "unknown";
            value = float_of_int secs; at = last_ts; source = node_cost.c_name })
        [ "todo"; "handed_off"; "blocked" ]) cycles

let median xs =
  match List.sort compare xs with
  | [] -> None
  | s -> let n = List.length s in
      Some (if n mod 2 = 1 then List.nth s (n / 2) else (List.nth s (n / 2 - 1) +. List.nth s (n / 2)) /. 2.)

let sum_metric samples m =
  List.fold_left (fun acc (s : sample) -> if s.metric = m then acc +. s.value else acc) 0. samples

let spend samples prefix =
  List.map (fun t -> (t, sum_metric samples (prefix ^ "." ^ t))) tokens

(* Roll-ups over one node's or one quest's samples and edges: what was
   measured, what was not (owner grades, missing sessions), wall, and
   spend by token field. Pure; order of samples never matters. *)
type rollup = {
  r_grades : int; r_grades_measured : int; r_handoffs : int; r_handoffs_measured : int;
  r_grade_walls : float list; r_grade_actives : float list;
  r_grade_spend : (string * float) list; r_author_spend : (string * float) list;
  r_author_walls : float list; r_author_actives : float list;   (* measure.1 *)
}

let values samples m = List.filter_map (fun (s : sample) -> if s.metric = m then Some s.value else None) samples

let rollup ~edges samples =
  let measured prefix = List.sort_uniq compare (List.filter_map (fun (s : sample) ->
      if String.starts_with ~prefix:(prefix ^ ".") s.metric then Some (s.node, s.cycle) else None) samples) in
  { r_grades = List.length (grade_spans edges);
    r_grades_measured = List.length (measured "grade");
    r_handoffs = List.length (List.filter (fun e -> e.e_edge = "handoff") edges);
    r_handoffs_measured = List.length (measured "author");
    r_grade_walls = values samples "grade.wall_s";
    r_grade_actives = values samples "grade.active_s";
    r_grade_spend = spend samples "grade"; r_author_spend = spend samples "author";
    r_author_walls = values samples "author.wall_s"; r_author_actives = values samples "author.active_s" }

let rollup_json ?partial_grades r =
  let f v = if Float.is_integer v && Float.abs v < 1e15 then `Int (int_of_float v) else `Float v in
  let stats = function
    | [] -> `Null
    | ws -> `Assoc [ ("median", f (Option.get (median ws))); ("min", f (List.fold_left min infinity ws));
                     ("max", f (List.fold_left max neg_infinity ws)); ("sum", f (List.fold_left ( +. ) 0. (List.sort compare ws))) ] in
  let partial_field =
    match partial_grades with
    | Some n -> [ ("partial_grades", `Int n) ]
    | None -> [] in
  `Assoc ([ ("grades", `Int r.r_grades); ("grades_measured", `Int r.r_grades_measured) ]
          @ partial_field
          @ [ ("handoffs", `Int r.r_handoffs); ("handoffs_measured", `Int r.r_handoffs_measured);
              ("grade_wall_s", stats r.r_grade_walls);
              ("grade_active_s", stats r.r_grade_actives);
              ("author_wall_s", stats r.r_author_walls); ("author_active_s", stats r.r_author_actives);
              ("spend", `Assoc [ ("grade", `Assoc (List.map (fun (k, v) -> (k, f v)) r.r_grade_spend));
                                 ("author", `Assoc (List.map (fun (k, v) -> (k, f v)) r.r_author_spend)) ]) ])
