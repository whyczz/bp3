(* Metrics sink and scrape (SQLite metrics table): reads/writes metric rows
   in bp3.sqlite and joins ledger grade/author spans to Claude Code, pi,
   and agy transcripts; the pure parts live in Metrics, Claude_tx, Pi_tx,
   and Agy_tx. *)
open Gitx

let node_text q node = Store.read_node_ledger_text q node

let sample_of_row ~quest ~node (r : Store_db.metric_row) : Metrics.sample option =
  match float_of_string_opt r.m_value_json with
  | None -> None
  | Some value ->
      Some
        {
          Metrics.metric = r.m_metric;
          quest;
          node;
          cycle = r.m_cycle;
          run = r.m_run_id;
          model = r.m_model;
          value;
          at = r.m_ts;
          source = r.m_harness;
        }

let row_of_sample (s : Metrics.sample) : Store_db.metric_row =
  let unit =
    match Metrics.find s.metric with
    | Some r -> r.unit_
    | None -> ""
  in
  {
    Store_db.m_ts = s.at;
    m_metric = s.metric;
    m_value_json = Printf.sprintf "%.17g" s.value;
    m_unit = unit;
    m_cycle = s.cycle;
    m_run_id = s.run;
    m_harness = s.source;
    m_model = s.model;
  }

let read_samples q node =
  Store.read_metrics q node
  |> List.filter_map (sample_of_row ~quest:q ~node)

(* Validate the whole batch first: one bad sample refuses all of it. *)
let append q node batch =
  List.iter (fun s -> match Metrics.validate s with
      | Ok () -> ()
      | Error (code, detail) ->
          err code (`Assoc [ ("node", json_str node); ("detail", json_str detail) ])
            ("Refused sample: " ^ detail) 1) batch;
  match Store.fold_node q node with
  | None -> not_found "node" node
  | Some _ ->
      let rows = List.map row_of_sample batch in
      Store.insert_metrics q node rows

(* ---------- where Claude Code keeps transcripts ---------- *)

(* Claude Code names a project dir after the session's cwd, with "/"
   and "." as "-". Sessions in this repo's central desks
   ($BP3_DESKS_DIR / ~/.bp3/desks/<repo>-<hash8>/...) and legacy
   .bp3/worktrees/ desks land under each desk's dir, so all three
   (main repo, central bucket, legacy worktrees) are scanned; nothing
   else is. The cwd may be the logical or the real path (/var vs
   /private/var), so both spellings match even if the desk dir no
   longer exists on disk. *)
let slug_of_path p = String.map (function '/' | '.' -> '-' | c -> c) p

let realpath_best p =
  let rec go cur tail =
    try
      let real = Unix.realpath cur in
      List.fold_left Filename.concat real tail
    with Unix.Unix_error _ ->
      let parent = Filename.dirname cur in
      if parent = cur then p
      else go parent (Filename.basename cur :: tail) in
  go p []

let candidate_roots p =
  List.sort_uniq compare [ p; realpath_best p ]

let main_root () =
  match git_common_dir () with
  | Some d when Filename.basename d = ".git" -> Filename.dirname d
  | _ -> current_root ()

let repo_desk_roots () =
  let active = [ Worktree.repo_desks_dir () ] in
  let legacy_home =
    match Worktree.legacy_home_repo_desks_dir () with
    | Some d -> [ d ]
    | None -> [] in
  List.concat_map candidate_roots (active @ legacy_home)
  |> List.sort_uniq compare

let default_dirs () =
  let base = Filename.concat (match Sys.getenv_opt "HOME" with Some h -> h | None -> "") ".claude/projects" in
  let mains = List.sort_uniq compare (List.map slug_of_path (candidate_roots (main_root ()))) in
  let central_prefixes =
    List.sort_uniq compare
      (List.map (fun r -> slug_of_path r ^ "-") (repo_desk_roots ())) in
  let legacy_tail = "-" ^ slug_of_path Layout.legacy_desks_root ^ "-" in
  let ours d =
    List.exists (fun main -> d = main || String.starts_with ~prefix:(main ^ legacy_tail) d) mains
    || List.exists (fun cp -> String.starts_with ~prefix:cp d) central_prefixes in
  if not (Sys.file_exists base && Sys.is_directory base) then []
  else
    Sys.readdir base |> Array.to_list |> List.sort compare |> List.filter ours
    |> List.map (Filename.concat base)

(* pi names a session dir after its cwd too, by its own rule (pi docs
   session-format.md): drop the leading separator, turn / \ : into -,
   and wrap in --...--. Dots stay, so a legacy desk is
   --<repo>-.bp3-worktrees-<slug>-- and a central desk is
   --<desks_base>-<repo_key>-<subpath>--. pi writes the files flat in
   that dir. Logical and real paths both match, as for Claude. *)
let pi_slug p =
  let p = if String.length p > 0 && (p.[0] = '/' || p.[0] = '\\') then String.sub p 1 (String.length p - 1) else p in
  "--" ^ String.map (function '/' | '\\' | ':' -> '-' | c -> c) p ^ "--"

let pi_dir_prefix p =
  let s = pi_slug (p ^ "/") in
  String.sub s 0 (String.length s - 2)

let pi_matches_prefix d pref =
  String.starts_with ~prefix:pref d
  && String.ends_with ~suffix:"--" d
  && String.length d > String.length pref + 2

let default_pi_dirs () =
  let base = Filename.concat (match Sys.getenv_opt "HOME" with Some h -> h | None -> "") ".pi/agent/sessions" in
  let roots = candidate_roots (main_root ()) in
  let centrals = repo_desk_roots () in
  let ours d =
    List.exists (fun r ->
        let main = pi_slug r in
        let legacy_pref = pi_dir_prefix (r ^ "/" ^ Layout.legacy_desks_root) in
        d = main || pi_matches_prefix d legacy_pref) roots
    || List.exists (fun c -> pi_matches_prefix d (pi_dir_prefix c)) centrals in
  if not (Sys.file_exists base && Sys.is_directory base) then []
  else
    Sys.readdir base |> Array.to_list |> List.sort compare |> List.filter ours
    |> List.map (Filename.concat base)

let default_agy_dirs () =
  let base = Filename.concat (match Sys.getenv_opt "HOME" with Some h -> h | None -> "") ".gemini/antigravity-cli/brain" in
  if Sys.file_exists base && Sys.is_directory base then [ base ] else []

let is_dir p = Sys.file_exists p && Sys.is_directory p
let read_file p = In_channel.with_open_bin p In_channel.input_all
let read_file_opt p = try Some (read_file p) with Sys_error _ -> None

(* agy stores each conversation under <brain>/<conv-id>/.system_generated/logs/transcript.jsonl,
   or directly as <dir>/<conv-id>/transcript.jsonl in compact fixtures. *)
let agy_files ?min_mtime dir =
  if not (is_dir dir) then []
  else
    Sys.readdir dir |> Array.to_list |> List.sort compare
    |> List.filter_map (fun conv ->
           let sub = Filename.concat dir conv in
           if not (is_dir sub) then None
           else
             let p1 = Filename.concat (Filename.concat (Filename.concat sub ".system_generated") "logs") "transcript.jsonl" in
             let p2 = Filename.concat sub "transcript.jsonl" in
             let pick = if Sys.file_exists p1 then Some p1 else if Sys.file_exists p2 then Some p2 else None in
             match pick, min_mtime with
             | Some p, Some mt ->
                 (try if (Unix.stat p).Unix.st_mtime >= mt -. 60. then Some (conv, p) else None with Unix.Unix_error _ -> Some (conv, p))
             | Some p, None -> Some (conv, p)
             | None, _ -> None)

let parse_agy_file (conv, path) =
  let full_path = Filename.concat (Filename.dirname path) "transcript_full.jsonl" in
  let full_text = read_file_opt full_path in
  Agy_tx.parse ~conv_id:conv ?full_text (read_file path)

let pi_files dir =
  if not (is_dir dir) then []
  else
    Sys.readdir dir |> Array.to_list |> List.sort compare
    |> List.filter (fun f -> Filename.check_suffix f ".jsonl")
    |> List.map (Filename.concat dir)

(* a pi session's run key: its header id, else the id in its file name
   (<ts>_<id>.jsonl) *)
let pi_run_of_path path (tx : Pi_tx.tx) =
  if tx.session <> "" then "pi:" ^ tx.session
  else
    let b = Filename.chop_suffix (Filename.basename path) ".jsonl" in
    "pi:" ^ (match String.index_opt b '_' with Some i -> String.sub b (i + 1) (String.length b - i - 1) | None -> b)

let subagent_files dir =
  if not (is_dir dir) then []
  else
    Sys.readdir dir |> Array.to_list |> List.sort compare
    |> List.concat_map (fun s ->
           let sub = Filename.concat (Filename.concat dir s) "subagents" in
           if not (is_dir sub) then []
           else
             Sys.readdir sub |> Array.to_list |> List.sort compare
             |> List.filter (fun f -> Filename.check_suffix f ".jsonl")
             |> List.map (Filename.concat sub))

(* run key from the path when the file does not name itself:
   <dir>/<session>/subagents/agent-<id>.jsonl *)
let agent_of_path path (tx : Claude_tx.tx) =
  if tx.agent <> "" then tx.agent
  else let b = Filename.chop_suffix (Filename.basename path) ".jsonl" in
    if String.starts_with ~prefix:"agent-" b then String.sub b 6 (String.length b - 6) else b

let run_of_path path (tx : Claude_tx.tx) =
  let session = if tx.session <> "" then tx.session
    else Filename.basename (Filename.dirname (Filename.dirname path)) in
  "claude:" ^ session ^ "/" ^ agent_of_path path tx

(* The harness report for one subagent file lives in the parent
   session file beside the session's folder. Its key is the agent id
   (<task-id>, whose last report covers a resumed agent's whole
   transcript), else the spawning call named in the .meta.json
   (<tool-use-id>, first stop only). Parents are big (tens of MB), so
   each is read once per scrape. *)
let meta_path path = Filename.chop_suffix path ".jsonl" ^ ".meta.json"
let parent_path path = Filename.dirname (Filename.dirname path) ^ ".jsonl"
let reports_cache : (string, (string * Claude_tx.report) list) Hashtbl.t = Hashtbl.create 4

let report_for path tx =
  let parent = parent_path path in
  let reports = match Hashtbl.find_opt reports_cache parent with
    | Some r -> r
    | None ->
        let r = try Claude_tx.reports_of_text (read_file parent) with Sys_error _ -> [] in
        Hashtbl.replace reports_cache parent r; r in
  match List.assoc_opt (agent_of_path path tx) reports with
  | Some r -> Some r
  | None ->
      (match (try Claude_tx.meta_tool_use_id (read_file (meta_path path)) with Sys_error _ -> None) with
       | Some id -> List.assoc_opt id reports
       | None -> None)

let grade_samples q node (sp : Metrics.grade_span) ~run ~at (c : Tx.cost) =
  let mk m v = { Metrics.metric = "grade." ^ m; quest = q; node; cycle = sp.g_cycle;
                 run; model = c.model; value = v; at;
                 source = Metrics.grade_transcripts.c_name } in
  let i = float_of_int in
  [ mk "wall_s" c.wall_s; mk "active_s" c.active_s; mk "tool_calls" (i c.tool_calls); mk "context_end" (i c.context_end);
    mk "tokens_in" (i c.tokens_in); mk "tokens_out" (i c.tokens_out);
    mk "tokens_cache_read" (i c.tokens_cache_read); mk "tokens_cache_write" (i c.tokens_cache_write);
    mk "tool_s" c.tool_s; mk "tool_errors" (i c.tool_errors); mk "turns" (i c.turns) ]

(* A grade transcript from any harness the scrape reads: Claude, pi, or agy. *)
type grader = Claude of string * Claude_tx.tx | Pi of string * Pi_tx.tx | Agy of string * Agy_tx.tx

let grader_prompt = function
  | Claude (_, tx) -> tx.first_prompt
  | Pi (_, tx) -> tx.first_prompt
  | Agy (_, tx) -> tx.first_prompt

let grader_role g =
  Option.value (Tx.extract_grade_role (grader_prompt g)) ~default:"correctness"

let joins g ~node (sp : Metrics.grade_span) =
  let prompt, first_ts, last_ts = match g with
    | Claude (_, tx) -> (tx.first_prompt, tx.first_ts, tx.last_ts)
    | Pi (_, tx) -> (tx.first_prompt, tx.first_ts, tx.last_ts)
    | Agy (_, tx) -> (tx.first_prompt, tx.first_ts, tx.last_ts) in
  Tx.prompt_names_grade prompt ~node ~commit:sp.g_commit
  && Tx.span_in_window ~first_ts ~last_ts ~handed_at:sp.handed_at ~graded_at:sp.graded_at

let join_line g ~node (sp : Metrics.grade_span) =
  Tx.join_line_names (grader_prompt g) ~node ~commit:sp.g_commit

let group_by_role (graders : grader list) =
  let insert acc g =
    let r = grader_role g in
    let rec update = function
      | [] -> [ (r, [ g ]) ]
      | (k, gs) :: rest when k = r -> (k, g :: gs) :: rest
      | hd :: rest -> hd :: update rest in
    update acc in
  List.fold_left insert [] graders
  |> List.map (fun (r, gs) -> (r, List.rev gs))

(* Partition claimants by specialist role (correctness | craft | red-chair;
   legacy untagged defaults to correctness). When multiple claimants exist,
   prefer those whose first line is the join line; ambiguous only when >= 2
   claimants share the same role. *)
let claimants_by_role graders ~node sp =
  let matched = List.filter (fun g -> joins g ~node sp) graders in
  let preferred =
    match matched with
    | _ :: _ :: _ ->
        (match List.filter (fun g -> join_line g ~node sp) matched with
         | (_ :: _) as jl -> jl
         | [] -> matched)
    | _ -> matched in
  group_by_role preferred

let brief_check_inputs brief_i prompt (t : Metrics.tally) =
  if Brief.is_verbatim prompt brief_i then { t with brief_verbatim = t.brief_verbatim + 1 }
  else { t with brief_edited = t.brief_edited + 1 }

type verified_role = {
  vr_role : string;
  vr_cost : Tx.cost;
  vr_run : string;
  vr_at : string;
  vr_prompt : string;
  vr_trace : Tx.joined_trace;
  vr_kind : [ `Checked | `Unchecked | `Self_checked ];
  vr_skipped_lines : int;
}

let mk_verified ~role ~node ~cycle ~path ~run ~cost ~at ~prompt ~events ~kind ~skipped_lines =
  let tr = {
    Tx.jt_node = node; jt_cycle = cycle; jt_role = "grade"; jt_path = path;
    jt_run = run; jt_context_end = cost.Tx.context_end; jt_turns = cost.turns;
    jt_tool_errors = cost.tool_errors; jt_events = events; jt_user_steps = [];
  } in
  { vr_role = role; vr_cost = cost; vr_run = run; vr_at = at; vr_prompt = prompt;
    vr_trace = tr; vr_kind = kind; vr_skipped_lines = skipped_lines }

let verify_one_grader ~role node (sp : Metrics.grade_span) = function
  | Claude (path, tx) ->
      let cost = Claude_tx.cost tx and run = run_of_path path tx in
      let covered r = Claude_tx.parse ?until:(Tx.seconds r.Claude_tx.r_at) (read_file path) in
      (match report_for path tx with
       | Some r when not (Claude_tx.checks (covered r) r) -> Error tx.skipped_lines
       | Some _ ->
           Ok (mk_verified ~role ~node ~cycle:sp.g_cycle ~path ~run ~cost ~at:tx.last_ts
                 ~prompt:tx.first_prompt ~events:tx.tool_events ~kind:`Checked ~skipped_lines:tx.skipped_lines)
       | None ->
           Ok (mk_verified ~role ~node ~cycle:sp.g_cycle ~path ~run ~cost ~at:tx.last_ts
                 ~prompt:tx.first_prompt ~events:tx.tool_events ~kind:`Unchecked ~skipped_lines:tx.skipped_lines))
  | Pi (path, tx) ->
      if Pi_tx.self_checks tx then
        let cost = Pi_tx.cost tx and run = pi_run_of_path path tx in
        Ok (mk_verified ~role ~node ~cycle:sp.g_cycle ~path ~run ~cost ~at:tx.last_ts
              ~prompt:tx.first_prompt ~events:tx.tool_events ~kind:`Self_checked ~skipped_lines:tx.skipped_lines)
      else Error tx.skipped_lines
  | Agy (path, tx) ->
      if Agy_tx.self_checks tx then
        let cost = Agy_tx.cost tx and run = "agy:" ^ tx.conv_id in
        Ok (mk_verified ~role ~node ~cycle:sp.g_cycle ~path ~run ~cost ~at:tx.last_ts
              ~prompt:tx.first_prompt ~events:tx.tool_events ~kind:`Self_checked ~skipped_lines:tx.skipped_lines)
      else Error tx.skipped_lines

(* Aggregate parallel multi-role specialist grader costs for one (node, cycle):
   tokens, tool_calls, turns, and tool_errors sum across roles; concurrent wall_s,
   tool_s, and peak context_end take max across roles. *)
let aggregate_role_costs (first : verified_role) (rest : verified_role list) =
  let vrs = first :: rest in
  let primary =
    match List.find_opt (fun v -> v.vr_role = "correctness") vrs with
    | Some v -> v
    | None -> first in
  let sum_int f = List.fold_left (fun acc v -> acc + f v.vr_cost) 0 vrs in
  let max_f f = List.fold_left (fun acc v -> Float.max acc (f v.vr_cost)) (f first.vr_cost) rest in
  let max_i f = List.fold_left (fun acc v -> max acc (f v.vr_cost)) (f first.vr_cost) rest in
  let latest_at = List.fold_left (fun acc v -> if v.vr_at > acc then v.vr_at else acc) first.vr_at rest in
  let cost = {
    Tx.wall_s = max_f (fun c -> c.wall_s);
    active_s = max_f (fun c -> c.active_s);
    tool_calls = sum_int (fun c -> c.tool_calls);
    context_end = max_i (fun c -> c.context_end);
    tokens_in = sum_int (fun c -> c.tokens_in);
    tokens_out = sum_int (fun c -> c.tokens_out);
    tokens_cache_read = sum_int (fun c -> c.tokens_cache_read);
    tokens_cache_write = sum_int (fun c -> c.tokens_cache_write);
    model = primary.vr_cost.model;
    tool_s = max_f (fun c -> c.tool_s);
    tool_errors = sum_int (fun c -> c.tool_errors);
    turns = sum_int (fun c -> c.turns);
  } in
  (cost, primary.vr_run, latest_at)

let grade_pass_with ~brief_inputs q node edges graders =
  let spans = Metrics.grade_spans edges in
  List.fold_left (fun (batch, traces, (t : Metrics.tally)) (sp : Metrics.grade_span) ->
      let t = { t with grades = t.grades + 1 } in
      match claimants_by_role (Lazy.force graders) ~node sp with
      | [] -> (batch, traces, { t with owner_graded = t.owner_graded + 1 })
      | by_role ->
          let singles =
            List.fold_right
              (fun (role, gs) acc ->
                match acc, gs with
                | Some xs, [ g ] -> Some ((role, g) :: xs)
                | _ -> None)
              by_role (Some []) in
          (match singles with
           | None -> (batch, traces, { t with ambiguous = t.ambiguous + 1 })
           | Some role_graders ->
               let results =
                 List.map (fun (role, g) -> verify_one_grader ~role node sp g) role_graders in
               let skipped_delta =
                 List.fold_left (fun acc -> function Ok v -> acc + v.vr_skipped_lines | Error sl -> acc + sl) 0 results in
               let t = { t with skipped_lines = t.skipped_lines + skipped_delta } in
               let verified =
                 List.fold_right
                   (fun r acc -> match acc, r with Some xs, Ok v -> Some (v :: xs) | _ -> None)
                   results (Some []) in
               (match verified with
                | None | Some [] ->
                    (batch, traces, { t with mismatched = t.mismatched + 1 })
                | Some (first :: rest as vrs) ->
                    let (cost, run, at) = aggregate_role_costs first rest in
                    let t =
                      if List.for_all (fun v -> v.vr_kind = `Checked) vrs then { t with checked = t.checked + 1 }
                      else if List.exists (fun v -> v.vr_kind = `Unchecked) vrs then { t with unchecked = t.unchecked + 1 }
                      else { t with self_checked = t.self_checked + 1 } in
                    let brief_i = brief_inputs sp in
                    let t =
                      List.fold_left (fun acc v -> brief_check_inputs brief_i v.vr_prompt acc) t vrs in
                    let new_traces = List.map (fun v -> v.vr_trace) vrs in
                    (batch @ grade_samples q node sp ~run ~at cost,
                     List.rev_append new_traces traces,
                     t)))) ([], [], Metrics.zero) spans

let grade_pass q node edges graders =
  let brief_inputs (sp : Metrics.grade_span) =
    Brief.inputs ~quest:q ~node ~cycle:sp.g_cycle ~commit:sp.g_commit ~upto:(Some sp.handed_at) in
  grade_pass_with ~brief_inputs q node edges graders

(* ---------- author windows (scrape.2 + agy.1) ---------- *)

let main_files dir =
  if not (is_dir dir) then []
  else
    Sys.readdir dir |> Array.to_list |> List.sort compare
    |> List.filter (fun f -> Filename.check_suffix f ".jsonl")
    |> List.map (Filename.concat dir)

type author_session =
  | Claude_s of string * Claude_tx.session
  | Agy_s of string * Agy_tx.tx

let session_key = function
  | Claude_s (_, s) -> "claude:" ^ s.s_id
  | Agy_s (_, tx) -> "agy:" ^ tx.conv_id

let session_casts s ~quest ~node ~commit ~from ~upto =
  match s with
  | Claude_s (_, cs) -> Claude_tx.casts_handoff cs ~quest ~node ~commit ~from ~upto
  | Agy_s (_, ax) -> Agy_tx.casts_handoff ax ~quest ~node ~commit ~from ~upto

(* Every handoff of the quest, in time order, finds the one session
   that cast it; each session's windows are then assigned together so
   no message is counted twice. Returns per node (samples, traces, tally). *)
let author_pass q all sessions =
  let secs ts = Option.value (Tx.seconds ts) ~default:0. in
  let spans =
    List.sort_uniq compare (List.map fst all)
    |> List.concat_map (fun n -> List.map (fun s -> (n, s)) (Metrics.author_spans ~node:n all))
    |> List.stable_sort (fun (_, (a : Metrics.author_span)) (_, b) -> compare a.a_upto b.a_upto) in
  let found = List.map (fun (n, (sp : Metrics.author_span)) ->
      match Tx.seconds sp.a_from, Tx.seconds sp.a_upto with
      | Some from, Some upto ->
          (n, sp, List.filter (fun s -> session_casts s ~quest:q ~node:n ~commit:sp.a_commit ~from ~upto) sessions)
      | _ -> (n, sp, [])) spans in
  let per_session = Hashtbl.create 4 in
  List.iter (fun (n, (sp : Metrics.author_span), ss) -> match ss with
      | [ s ] ->
          let k = session_key s in
          let key = n ^ "|" ^ string_of_int sp.a_cycle ^ "|" ^ sp.a_upto in
          let prev = Option.value (Hashtbl.find_opt per_session k) ~default:(s, []) in
          Hashtbl.replace per_session k (s, snd prev @ [ (key, secs sp.a_from, secs sp.a_upto) ])
      | _ -> ()) found;
  let assigned_c = Hashtbl.create 16 and assigned_a = Hashtbl.create 16 in
  Hashtbl.iter (fun _ (s, windows) -> match s with
      | Claude_s (p, cs) ->
          List.iter (fun (w : Claude_tx.window_spend) -> Hashtbl.replace assigned_c w.w_key (p, cs, w))
            (Claude_tx.assign cs windows)
      | Agy_s (p, ax) ->
          List.iter (fun (w : Agy_tx.window_spend) -> Hashtbl.replace assigned_a w.w_key (p, ax, w))
            (Agy_tx.assign ax windows)) per_session;
  let out = Hashtbl.create 8 in
  let add n (batch, trs, (t : Metrics.tally)) =
    let (b0, tr0, t0) = Option.value (Hashtbl.find_opt out n) ~default:([], [], Metrics.zero) in
    Hashtbl.replace out n (b0 @ batch, tr0 @ trs,
      { t0 with handoffs = t0.handoffs + t.handoffs; authored = t0.authored + t.authored;
                author_missing = t0.author_missing + t.author_missing;
                author_ambiguous = t0.author_ambiguous + t.author_ambiguous;
                author_bad_usage = t0.author_bad_usage + t.author_bad_usage }) in
  let emit_author n (sp : Metrics.author_span) ~run ~path (c : Tx.cost) ~t_wall ~t_active ~t_tool events user_steps =
    let mkf m v = { Metrics.metric = "author." ^ m; quest = q; node = n; cycle = sp.a_cycle;
                    run; model = c.model; value = v; at = sp.a_upto;
                    source = Metrics.author_window.c_name } in
    let mk m v = mkf m (float_of_int v) in
    let tr = { Tx.jt_node = n; jt_cycle = sp.a_cycle; jt_role = "author"; jt_path = path;
               jt_run = run; jt_context_end = c.context_end; jt_turns = c.turns;
               jt_tool_errors = c.tool_errors; jt_events = events; jt_user_steps = user_steps } in
    ([ mk "tool_calls" c.tool_calls; mk "tokens_in" c.tokens_in; mk "tokens_out" c.tokens_out;
       mk "tokens_cache_read" c.tokens_cache_read; mk "tokens_cache_write" c.tokens_cache_write;
       mkf "wall_s" t_wall; mkf "active_s" t_active; mkf "tool_s" t_tool;
       mk "tool_errors" c.tool_errors; mk "turns" c.turns ], [ tr ]) in
  List.iter (fun (n, (sp : Metrics.author_span), ss) ->
      let one = { Metrics.zero with handoffs = 1 } in
      match ss with
      | [] -> add n ([], [], { one with author_missing = 1 })
      | _ :: _ :: _ -> add n ([], [], { one with author_ambiguous = 1 })
      | [ Claude_s _ ] ->
          let key = n ^ "|" ^ string_of_int sp.a_cycle ^ "|" ^ sp.a_upto in
          let (path, cs, (w : Claude_tx.window_spend)) = Hashtbl.find assigned_c key in
          if w.w_bad > 0 then add n ([], [], { one with author_bad_usage = 1 }) else
          if w.w_msgs = [] then add n ([], [], { one with author_missing = 1 }) else
          let c = Claude_tx.author_cost ~tool_errors:w.w_errors w.w_msgs w.w_tools in
          let tm = Claude_tx.window_times cs ~from:(secs sp.a_from) ~upto:(secs sp.a_upto) in
          let batch, trs = emit_author n sp ~run:("claude:" ^ cs.s_id) ~path c
            ~t_wall:tm.t_wall ~t_active:tm.t_active ~t_tool:tm.t_tool w.w_events w.w_user_steps in
          add n (batch, trs, { one with authored = 1 })
      | [ Agy_s _ ] ->
          let key = n ^ "|" ^ string_of_int sp.a_cycle ^ "|" ^ sp.a_upto in
          let (path, ax, (w : Agy_tx.window_spend)) = Hashtbl.find assigned_a key in
          if w.w_bad > 0 then add n ([], [], { one with author_bad_usage = 1 }) else
          if w.w_msgs = [] then add n ([], [], { one with author_missing = 1 }) else
          let c = Agy_tx.author_cost w.w_msgs w.w_tools w.w_errors in
          let tm = Agy_tx.window_times ax ~from:(secs sp.a_from) ~upto:(secs sp.a_upto) in
          let batch, trs = emit_author n sp ~run:("agy:" ^ ax.conv_id) ~path c
            ~t_wall:tm.t_wall ~t_active:tm.t_active ~t_tool:tm.t_tool w.w_events w.w_user_steps in
          add n (batch, trs, { one with authored = 1 })) found;
  out

let load_all_inputs ~edges ~dirs ~pi_dirs ~agy_dirs =
  let min_mtime =
    let stamps = List.concat_map (fun (_, es) -> List.filter_map (fun (e : Metrics.edge) -> Tx.seconds e.e_ts) es) edges in
    match stamps with [] -> None | x :: xs -> Some (List.fold_left Float.min x xs) in
  let agy_parsed = lazy (
    List.concat_map (agy_files ?min_mtime) agy_dirs
    |> List.map (fun ((_, path) as pair) -> (path, parse_agy_file pair))) in
  let graders = lazy (
    (List.concat_map subagent_files dirs |> List.map (fun f -> Claude (f, Claude_tx.parse (read_file f))))
    @ (List.concat_map pi_files pi_dirs |> List.map (fun f -> Pi (f, Pi_tx.parse (read_file f))))
    @ (Lazy.force agy_parsed |> List.map (fun (p, tx) -> Agy (p, tx)))) in
  let sessions =
    (List.concat_map main_files dirs |> List.map (fun f -> Claude_s (f, Claude_tx.parse_session (read_file f))))
    @ (Lazy.force agy_parsed |> List.map (fun (p, tx) -> Agy_s (p, tx))) in
  (graders, sessions)

(* Reusable read-only trace join for Warden Layer 2 (zero writes). *)
let joined_traces q ~dirs ~pi_dirs ~agy_dirs =
  let nodes = Store.list_nodes q in
  let edges = List.map (fun n -> (n, Metrics.edges_of_text (node_text q n))) nodes in
  let all = List.concat_map (fun (n, es) -> List.map (fun e -> (n, e)) es) edges in
  let graders, sessions = load_all_inputs ~edges ~dirs ~pi_dirs ~agy_dirs in
  let authors = author_pass q all sessions in
  List.concat_map (fun (node, es) ->
      let _, g_trs, _ = grade_pass q node es graders in
      let _, a_trs, _ = Option.value (Hashtbl.find_opt authors node) ~default:([], [], Metrics.zero) in
      List.rev g_trs @ a_trs)
    edges

let scrape q ~dirs ~pi_dirs ?(agy_dirs = []) () =
  let nodes = Store.list_nodes q in
  let edges = List.map (fun n -> (n, Metrics.edges_of_text (node_text q n))) nodes in
  let all = List.concat_map (fun (n, es) -> List.map (fun e -> (n, e)) es) edges in
  let graders, sessions = load_all_inputs ~edges ~dirs ~pi_dirs ~agy_dirs in
  let authors = author_pass q all sessions in
  List.map (fun (node, es) ->
      let gb, _, gt = grade_pass q node es graders in
      let ab, _, (at : Metrics.tally) = Option.value (Hashtbl.find_opt authors node) ~default:([], [], Metrics.zero) in
      let batch = gb @ ab in
      let written, skipped = if batch = [] then (0, 0) else append q node batch in
      (node, { gt with written; skipped; handoffs = at.handoffs; authored = at.authored;
                       author_missing = at.author_missing; author_ambiguous = at.author_ambiguous;
                       author_bad_usage = at.author_bad_usage }))
    edges

(* ---------- views ---------- *)

let num v = if Float.is_integer v && Float.abs v < 1e15 then `Int (int_of_float v) else `Float v

(* nodes -> cycles -> grade|author|timing -> fields; grade and author
   carry their model and run, timing (derived from the ledger) none *)
let node_view samples =
  let cycles = List.sort_uniq compare (List.map (fun (s : Metrics.sample) -> s.cycle) samples) in
  `Assoc [ ("cycles", `Assoc (List.map (fun c ->
       let in_c = List.filter (fun (s : Metrics.sample) -> s.cycle = c) samples in
       let kinds = List.sort_uniq compare (List.map (fun (s : Metrics.sample) ->
           List.hd (String.split_on_char '.' s.metric)) in_c) in
       (string_of_int c, `Assoc (List.map (fun k ->
            let mine = List.filter (fun (s : Metrics.sample) ->
                String.starts_with ~prefix:(k ^ ".") s.metric) in_c in
            let field (s : Metrics.sample) =
              (String.sub s.metric (String.length k + 1) (String.length s.metric - String.length k - 1), num s.value) in
            let first = List.hd mine in
            if k = "cycle" then ("timing", `Assoc (List.map field mine))
            else (k, `Assoc (List.map field mine @ [ ("model", json_str first.model); ("run", json_str first.run) ])))
          kinds))) cycles)) ]

(* derive.1: per node, the stored samples plus the derived timing, and
   a roll-up; per quest, the roll-up of every node. Nothing derived is
   written: it is computed from samples and ledger at each read. *)
let view q =
  let nodes = List.map (fun n ->
      let edges = Metrics.edges_of_text (node_text q n) in
      (n, edges, read_samples q n, Metrics.derive_timing ~quest:q ~node:n edges)) (Store.list_nodes q) in
  let all_edges = List.concat_map (fun (_, es, _, _) -> es) nodes in
  let all_samples = List.concat_map (fun (_, _, ss, _) -> ss) nodes in
  `Assoc [ ("ok", `Bool true); ("quest", json_str q);
           ("rollup", Metrics.rollup_json (Metrics.rollup ~edges:all_edges all_samples));
           ("nodes", `Assoc (List.map (fun (n, edges, samples, derived) ->
                (n, match node_view (samples @ derived) with
                 | `Assoc fs -> `Assoc (fs @ [ ("rollup", Metrics.rollup_json (Metrics.rollup ~edges samples)) ])
                 | v -> v)) nodes)) ]

let scrape_view q ~dirs ~pi_dirs ?(agy_dirs = []) () =
  let res = scrape q ~dirs ~pi_dirs ~agy_dirs () in
  (* a number bp3 could not check was not written: a finding, exit 1 *)
  let unwritten = List.exists (fun (_, (t : Metrics.tally)) -> t.mismatched > 0 || t.author_bad_usage > 0) res in
  (`Assoc [ ("ok", `Bool (not unwritten)); ("quest", json_str q);
            ("dirs", `List (List.map json_str dirs)); ("pi_dirs", `List (List.map json_str pi_dirs));
            ("agy_dirs", `List (List.map json_str agy_dirs));
            ("nodes", `Assoc (List.map (fun (n, t) -> (n, Metrics.tally_json t)) res)) ],
   if unwritten then 1 else 0)
