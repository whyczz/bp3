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
      let existing = read_samples q node in
      let (to_insert, pre_skipped, replace_cycles) = Metrics.plan_grade_upsert ~existing batch in
      let rows = List.map row_of_sample to_insert in
      let (written, ins_skipped) =
        if replace_cycles = [] then
          if rows = [] then (0, 0) else Store.insert_metrics q node rows
        else
          Store.replace_grade_metrics q node ~cycles:replace_cycles rows in
      (written, pre_skipped + ins_skipped)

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
  let active = [ Worktree.repo_desks_dir (); Worktree.repo_evidence_dir () ] in
  let legacy_home =
    match Worktree.legacy_home_repo_desks_dir () with
    | Some d -> [ d ]
    | None -> [] in
  List.concat_map candidate_roots (active @ legacy_home)
  |> List.sort_uniq compare

type transcript_warning = {
  tw_dir : string;
  tw_errno : string;
}

let dedup_warnings (ws : transcript_warning list) =
  List.sort_uniq compare ws

let errno_str = function
  | Unix.EPERM -> "EPERM"
  | Unix.EACCES -> "EACCES"
  | e -> Unix.error_message e

let transcript_warning_message w =
  Printf.sprintf
    "Transcript directory %s is unreadable (%s); session telemetry from this root was skipped."
    w.tw_dir w.tw_errno

let transcript_warning_to_json w =
  `Assoc [
    ("code", `String Names.w_transcript_unreadable);
    ("dir", `String w.tw_dir);
    ("errno", `String w.tw_errno);
    ("message", `String (transcript_warning_message w));
  ]

let transcript_warning_to_line w =
  Printf.sprintf "warning: %s (%s): %s (session telemetry from this root was skipped)"
    Names.w_transcript_unreadable w.tw_errno w.tw_dir

let read_dir_sorted_unix dir =
  let dh = Unix.opendir dir in
  Fun.protect
    ~finally:(fun () -> try Unix.closedir dh with Unix.Unix_error _ -> ())
    (fun () ->
      let rec loop acc =
        match Unix.readdir dh with
        | "." | ".." -> loop acc
        | entry -> loop (entry :: acc)
        | exception End_of_file -> List.sort String.compare acc
      in
      loop [])

let probe_dir_readable dir =
  try
    if (Unix.stat dir).Unix.st_kind <> Unix.S_DIR then (false, [])
    else
      let dh = Unix.opendir dir in
      Fun.protect
        ~finally:(fun () -> try Unix.closedir dh with Unix.Unix_error _ -> ())
        (fun () -> (true, []))
  with
  | Unix.Unix_error ((Unix.EPERM | Unix.EACCES) as e, _, _) ->
      (false, [ { tw_dir = dir; tw_errno = errno_str e } ])
  | Unix.Unix_error _ -> (false, [])

let probe_dir_entries dir =
  try
    if (Unix.stat dir).Unix.st_kind <> Unix.S_DIR then ([], [])
    else (read_dir_sorted_unix dir, [])
  with
  | Unix.Unix_error ((Unix.EPERM | Unix.EACCES) as e, _, _) ->
      ([], [ { tw_dir = dir; tw_errno = errno_str e } ])
  | Unix.Unix_error _ -> ([], [])

let probe_stat_opt path =
  try Ok (Some (Unix.stat path))
  with
  | Unix.Unix_error ((Unix.EPERM | Unix.EACCES) as e, _, _) -> Error e
  | Unix.Unix_error _ -> Ok None

let default_dirs () =
  let base = Filename.concat (match Db.getenv_opt "HOME" with Some h -> h | None -> "") ".claude/projects" in
  let mains = List.sort_uniq compare (List.map slug_of_path (candidate_roots (main_root ()))) in
  let central_prefixes =
    List.sort_uniq compare
      (List.map (fun r -> slug_of_path r ^ "-") (repo_desk_roots ())) in
  let legacy_tail = "-" ^ slug_of_path Layout.legacy_desks_root ^ "-" in
  let ours d =
    List.exists (fun main -> d = main || String.starts_with ~prefix:(main ^ legacy_tail) d) mains
    || List.exists (fun cp -> String.starts_with ~prefix:cp d) central_prefixes in
  let (entries, ws) = probe_dir_entries base in
  (entries |> List.filter ours |> List.map (Filename.concat base), ws)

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

let pi_sessions_base () =
  Filename.concat (match Db.getenv_opt "HOME" with Some h -> h | None -> "") ".pi/agent/sessions"

let default_pi_dirs () =
  let base = pi_sessions_base () in
  let roots = candidate_roots (main_root ()) in
  let centrals = repo_desk_roots () in
  let ours d =
    List.exists (fun r ->
        let main = pi_slug r in
        let legacy_pref = pi_dir_prefix (r ^ "/" ^ Layout.legacy_desks_root) in
        d = main || pi_matches_prefix d legacy_pref) roots
    || List.exists (fun c -> pi_matches_prefix d (pi_dir_prefix c)) centrals in
  let (entries, ws) = probe_dir_entries base in
  (entries |> List.filter ours |> List.map (Filename.concat base), ws)

let default_agy_dirs () =
  let base = Filename.concat (match Db.getenv_opt "HOME" with Some h -> h | None -> "") ".gemini/antigravity-cli/brain" in
  let (ok, ws) = probe_dir_readable base in
  ((if ok then [ base ] else []), ws)

let probe_explicit_dirs dirs =
  List.fold_left (fun acc d ->
      let (_, ws) = probe_dir_readable d in
      List.rev_append ws acc) [] dirs
  |> dedup_warnings

let resolve_dirs ~dirs ~pi_dirs ~agy_dirs =
  let (ds, w_cl) =
    if dirs = [] then default_dirs ()
    else (dirs, probe_explicit_dirs dirs) in
  let (pds, w_pi) =
    if pi_dirs = [] then default_pi_dirs ()
    else (pi_dirs, probe_explicit_dirs pi_dirs) in
  let (ads, w_agy) =
    if agy_dirs = [] then default_agy_dirs ()
    else (agy_dirs, probe_explicit_dirs agy_dirs) in
  (ds, pds, ads, dedup_warnings (w_cl @ w_pi @ w_agy))

let read_file p = In_channel.with_open_bin p In_channel.input_all
let read_file_opt p = try Some (read_file p) with Sys_error _ -> None

(* agy stores each conversation under <brain>/<conv-id>/.system_generated/logs/transcript.jsonl,
   or directly as <dir>/<conv-id>/transcript.jsonl in compact fixtures. *)
let agy_files ?min_mtime dir =
  let (entries, top_ws) = probe_dir_entries dir in
  let (pairs_rev, sub_ws_rev) =
    List.fold_left (fun (acc_p, acc_w) conv ->
        let sub = Filename.concat dir conv in
        match probe_stat_opt sub with
        | Error e -> (acc_p, { tw_dir = sub; tw_errno = errno_str e } :: acc_w)
        | Ok None -> (acc_p, acc_w)
        | Ok (Some st) when st.Unix.st_kind <> Unix.S_DIR -> (acc_p, acc_w)
        | Ok (Some _) ->
            let p1 = Filename.concat (Filename.concat (Filename.concat sub ".system_generated") "logs") "transcript.jsonl" in
            let p2 = Filename.concat sub "transcript.jsonl" in
            let pick_res =
              match probe_stat_opt p1 with
              | Error e -> Error e
              | Ok (Some st1) -> Ok (Some (p1, st1))
              | Ok None ->
                  (match probe_stat_opt p2 with
                   | Error e -> Error e
                   | Ok (Some st2) -> Ok (Some (p2, st2))
                   | Ok None -> Ok None) in
            (match pick_res with
             | Error e -> (acc_p, { tw_dir = sub; tw_errno = errno_str e } :: acc_w)
             | Ok None -> (acc_p, acc_w)
             | Ok (Some (p, st_p)) ->
                 let keep = match min_mtime with
                   | None -> true
                   | Some mt -> st_p.Unix.st_mtime >= mt -. 60. in
                 if keep then ((conv, p) :: acc_p, acc_w) else (acc_p, acc_w)))
      ([], []) entries in
  (List.rev pairs_rev, dedup_warnings (top_ws @ List.rev sub_ws_rev))

let parse_agy_file (conv, path) =
  let full_path = Filename.concat (Filename.dirname path) "transcript_full.jsonl" in
  let full_text = read_file_opt full_path in
  Agy_tx.parse ~conv_id:conv ?full_text (read_file path)

let pi_files dir =
  let (entries, ws) = probe_dir_entries dir in
  (entries
   |> List.filter (fun f -> Filename.check_suffix f ".jsonl")
   |> List.map (Filename.concat dir),
   ws)

let stem_of_jsonl path =
  let b = Filename.basename path in
  if Filename.check_suffix b ".jsonl" then Filename.chop_suffix b ".jsonl" else b

let pi_sid_of_path path =
  let b = stem_of_jsonl path in
  match String.index_opt b '_' with
  | Some i when i + 1 < String.length b -> String.sub b (i + 1) (String.length b - i - 1)
  | _ -> b

(* Shared Pi session id helper: header id, else the id in its file name (<ts>_<id>.jsonl). *)
let pi_session_id path (tx : Pi_tx.tx) =
  if tx.session <> "" then tx.session else pi_sid_of_path path

let pi_run_of_path path (tx : Pi_tx.tx) =
  "pi:" ^ pi_session_id path tx

(* Targeted cross-directory lookup of missing ledger-bound Pi session files under
   ~/.pi/agent/sessions/*/ strictly by filename pi_sid_of_path (Ticket #149). *)
let bound_pi_session_files ~missing_sids =
  if missing_sids = [] then ([], [])
  else
    let base = pi_sessions_base () in
    let (subdirs, top_ws) = probe_dir_entries base in
    let (hits_rev, sub_ws_rev) =
      List.fold_left (fun (acc_f, acc_w) sub ->
          let dir = Filename.concat base sub in
          let (fs, ws) = pi_files dir in
          let matched =
            List.filter (fun p -> List.mem (pi_sid_of_path p) missing_sids) fs in
          (List.rev_append matched acc_f, List.rev_append ws acc_w))
        ([], []) subdirs in
    (List.sort_uniq String.compare (List.rev hits_rev),
     dedup_warnings (top_ws @ List.rev sub_ws_rev))

let subagent_files dir =
  let (sessions, top_ws) = probe_dir_entries dir in
  let (files_rev, sub_ws_rev) =
    List.fold_left (fun (acc_f, acc_w) s ->
        let sub = Filename.concat (Filename.concat dir s) "subagents" in
        let (entries, ws) = probe_dir_entries sub in
        let matched =
          entries
          |> List.filter (fun f -> Filename.check_suffix f ".jsonl")
          |> List.map (Filename.concat sub) in
        (List.rev_append matched acc_f, List.rev_append ws acc_w))
      ([], []) sessions in
  (List.rev files_rev, dedup_warnings (top_ws @ List.rev sub_ws_rev))

(* run key from the path when the file does not name itself:
   <dir>/<session>/subagents/agent-<id>.jsonl *)
let agent_of_path path (tx : Claude_tx.tx) =
  if tx.agent <> "" then tx.agent
  else let b = Filename.chop_suffix (Filename.basename path) ".jsonl" in
    if String.starts_with ~prefix:"agent-" b then String.sub b 6 (String.length b - 6) else b

let claude_session_id path (tx : Claude_tx.tx) =
  if tx.session <> "" then tx.session
  else Filename.basename (Filename.dirname (Filename.dirname path))

let run_of_path path (tx : Claude_tx.tx) =
  "claude:" ^ claude_session_id path tx ^ "/" ^ agent_of_path path tx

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

let grade_samples q node (sp : Metrics.grade_span) ~run ~at ~roles ?(role_names = []) (c : Tx.cost) =
  let mk m v = { Metrics.metric = "grade." ^ m; quest = q; node; cycle = sp.g_cycle;
                 run; model = c.model; value = v; at;
                 source = Metrics.grade_transcripts.c_name } in
  let i = float_of_int in
  let role_rows =
    role_names
    |> List.filter (fun r -> List.mem r Backpack.valid_grade_roles)
    |> Metrics.sort_roles
    |> List.map (fun r -> mk ("role." ^ r) 1.) in
  [ mk "wall_s" c.wall_s; mk "active_s" c.active_s; mk "tool_calls" (i c.tool_calls); mk "context_end" (i c.context_end);
    mk "tokens_in" (i c.tokens_in); mk "tokens_out" (i c.tokens_out);
    mk "tokens_cache_read" (i c.tokens_cache_read); mk "tokens_cache_write" (i c.tokens_cache_write);
    mk "tool_s" c.tool_s; mk "tool_errors" (i c.tool_errors); mk "turns" (i c.turns);
    mk "roles" (i (max 1 roles)) ]
  @ role_rows

(* A grade transcript from any harness the scrape reads: Claude, pi, or agy. *)
type grader = Claude of string * Claude_tx.tx | Pi of string * Pi_tx.tx | Agy of string * Agy_tx.tx

let grader_prompt = function
  | Claude (_, tx) -> tx.first_prompt
  | Pi (_, tx) -> tx.first_prompt
  | Agy (_, tx) -> tx.first_prompt

let role_from_brief_filename ?node ?cycle prompt =
  let roles = [ "correctness"; "craft"; "red-chair" ] in
  let pat_for r =
    let rq = Str.quote r in
    match node, cycle with
    | Some n, Some c ->
        let nq = Str.quote n and cs = string_of_int c in
        Str.regexp
          (Printf.sprintf
             "\\(brief-%s-c%s\\(-a[0-9]+\\)?-%s\\.md\\|/%s/c%s-a[0-9]+-%s\\.md\\)"
             nq cs rq nq cs rq)
    | Some n, None ->
        let nq = Str.quote n in
        Str.regexp
          (Printf.sprintf
             "\\(brief-%s-c[0-9]+\\(-a[0-9]+\\)?-%s\\.md\\|/%s/c[0-9]+-a[0-9]+-%s\\.md\\)"
             nq rq nq rq)
    | _ ->
        Str.regexp
          (Printf.sprintf
             "\\(brief-[^ \t\n/]+-c[0-9]+\\(-a[0-9]+\\)?-%s\\.md\\|/c[0-9]+-a[0-9]+-%s\\.md\\)"
             rq rq) in
  let has_role r =
    try ignore (Str.search_forward (pat_for r) prompt 0); true
    with Not_found -> false in
  match List.filter has_role roles with
  | [ r ] -> Some r
  | _ -> None

let grader_role ?node ?cycle g =
  let prompt = grader_prompt g in
  match Tx.extract_grade_role prompt with
  | Some r -> r
  | None -> (
      match role_from_brief_filename ?node ?cycle prompt with
      | Some r -> r
      | None -> "correctness")

let joins g ~node (sp : Metrics.grade_span) =
  let prompt, first_ts, last_ts = match g with
    | Claude (_, tx) -> (tx.first_prompt, tx.first_ts, tx.last_ts)
    | Pi (_, tx) -> (tx.first_prompt, tx.first_ts, tx.last_ts)
    | Agy (_, tx) -> (tx.first_prompt, tx.first_ts, tx.last_ts) in
  Tx.prompt_names_grade prompt ~node ~commit:sp.g_commit
  && Tx.span_in_window ~first_ts ~last_ts ~handed_at:sp.handed_at ~graded_at:sp.graded_at

let join_line g ~node (sp : Metrics.grade_span) =
  Tx.join_line_names (grader_prompt g) ~node ~commit:sp.g_commit

let group_by_role ?node ?cycle (graders : grader list) =
  let insert acc g =
    let r = grader_role ?node ?cycle g in
    let rec update = function
      | [] -> [ (r, [ g ]) ]
      | (k, gs) :: rest when k = r -> (k, g :: gs) :: rest
      | hd :: rest -> hd :: update rest in
    update acc in
  List.fold_left insert [] graders
  |> List.map (fun (r, gs) -> (r, List.rev gs))

(* Partition claimants by specialist role (correctness | craft | red-chair;
   line-1 [<role>] marker falling back to brief-<node>-c<cycle>-<role>.md
   filename, else correctness) BEFORE applying per-role join_line tie-breaking
   so a line-1 join in one role never drops a valid sibling role. *)
let claimants_by_role ?quest graders ~node (sp : Metrics.grade_span) =
  let matched = List.filter (fun g -> joins g ~node sp) graders in
  let narrow_role gs =
    let after_jl =
      match gs with
      | _ :: _ :: _ -> (
          match List.filter (fun g -> join_line g ~node sp) gs with
          | (_ :: _) as jl -> jl
          | [] -> gs)
      | _ -> gs in
    match quest, after_jl with
    | Some q, _ :: _ :: _ -> (
        match List.filter (fun g -> Tx.contains (grader_prompt g) q) after_jl with
        | (_ :: _) as qm -> qm
        | [] -> after_jl)
    | _ -> after_jl in
  group_by_role ~node ~cycle:sp.g_cycle matched
  |> List.map (fun (r, gs) -> (r, narrow_role gs))

let brief_check_inputs ?(prepared_match = false) brief_i prompt (t : Metrics.tally) =
  if prepared_match || Brief.is_verbatim prompt brief_i then { t with brief_verbatim = t.brief_verbatim + 1 }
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
    jt_run = run; jt_model = cost.Tx.model; jt_context_end = cost.Tx.context_end; jt_turns = cost.turns;
    jt_tool_errors = cost.tool_errors; jt_events = events; jt_user_steps = [];
  } in
  { vr_role = role; vr_cost = cost; vr_run = run; vr_at = at; vr_prompt = prompt;
    vr_trace = tr; vr_kind = kind; vr_skipped_lines = skipped_lines }

let attempt_re = Str.regexp "c[0-9]+-a\\([0-9]+\\)-\\(correctness\\|craft\\|red-chair\\)\\.md"
let digest_re = Str.regexp "Digest: \\([0-9a-fA-F]+\\)"

let extract_attempt_and_digest prompt =
  let attempt =
    try
      ignore (Str.search_forward attempt_re prompt 0);
      int_of_string_opt (Str.matched_group 1 prompt)
    with Not_found -> None in
  let digest =
    try
      ignore (Str.search_forward digest_re prompt 0);
      let d = String.trim (Str.matched_group 1 prompt) in
      if d <> "" then Some d else None
    with Not_found -> None in
  (attempt, digest)

let extract_stub_meta prompt =
  let lines = String.split_on_char '\n' prompt |> List.map String.trim in
  match List.find_opt (fun l -> Tx.contains l "Digest: ") lines with
  | None -> (None, None)
  | Some l ->
      let parts = Str.split (Str.regexp_string " | ") l in
      let brief_file =
        List.find_map (fun p ->
          match Util.strip_prefix ~prefix:"Brief file: " p with
          | Some s ->
              let t = String.trim s in
              if t <> "" then Some t else None
          | None -> None) parts in
      let desk =
        List.find_map (fun p ->
          match Util.strip_prefix ~prefix:"Desk: " p with
          | Some s ->
              let t = String.trim s in
              if t <> "" then Some t else None
          | None -> None) parts in
      (brief_file, desk)

let extract_stub_desk prompt = snd (extract_stub_meta prompt)

type digest_detail = {
  dd_expected : string;
  dd_expected_source : string;
  dd_observed : string;
  dd_observed_source : string;
}

type prepared_evidence = {
  pe_digests : ((int * int * string) * string) list; (* (cycle, attempt, role) -> brief_digest *)
  pe_consumed : ((int * string) * string list) list; (* (cycle, role) -> consumed child_ids *)
}

let empty_prepared_evidence = { pe_digests = []; pe_consumed = [] }

let prepared_evidence_of_text text =
  let digests = Hashtbl.create 8 in
  let consumed = Hashtbl.create 8 in
  let add_binding b =
    let cyc = Util.get_int b "cycle" 0 and att = Util.get_int b "attempt" 0 in
    if cyc > 0 && att > 0 then
      match Util.member "roles" b with
      | `List rs ->
          List.iter (fun r ->
            let role = Util.get_str r "role" "" and dg = Util.get_str r "brief_digest" "" in
            if role <> "" && dg <> "" then Hashtbl.replace digests (cyc, att, role) dg) rs
      | _ -> () in
  let add_consumed cyc results =
    if cyc > 0 then
      List.iter (fun r ->
        let cid = Util.get_str r "child_id" "" in
        let role = Util.get_str (Util.member "answer" r) "role" "" in
        if cid <> "" && role <> "" then
          let prev = Option.value (Hashtbl.find_opt consumed (cyc, role)) ~default:[] in
          if not (List.mem cid prev) then Hashtbl.replace consumed (cyc, role) (cid :: prev)) results in
  String.split_on_char '\n' text
  |> List.iter (fun line ->
      let line = String.trim line in
      if line <> "" then
        match try Some (Yojson.Safe.from_string line) with Yojson.Json_error _ -> None with
        | None -> ()
        | Some j ->
            let edge = Util.get_str j "edge" "" in
            if edge = "prepare_grade" then
              add_binding (Util.member "binding" j)
            else if edge = "grade" then begin
              let ev = Util.member "evidence" j in
              if ev <> `Null then begin
                let b = Util.member "binding" ev in
                add_binding b;
                let cyc = Util.get_int b "cycle" 0 in
                match Util.member "results" ev with
                | `List rs -> add_consumed cyc rs
                | _ -> ()
              end
            end);
  { pe_digests = Hashtbl.fold (fun k v acc -> (k, v) :: acc) digests [];
    pe_consumed = Hashtbl.fold (fun k v acc -> (k, v) :: acc) consumed [] }

let lookup_prepared_digest ~prepared_digests ~cycle ~attempt ~role =
  match attempt with
  | Some att -> List.assoc_opt (cycle, att, role) prepared_digests
  | None ->
      (* Single-attempt fallback if prompt omitted cN-aM filename *)
      match List.filter (fun ((c, _, r), _) -> c = cycle && r = role) prepared_digests with
      | [ (_, dg) ] -> Some dg
      | _ -> None

let check_stub_digest ?(prepared_digests = []) ?(cycle = 0) ~role ~brief_i prompt =
  let attempt_opt, digest_opt = extract_attempt_and_digest prompt in
  match digest_opt with
  | None -> Ok false
  | Some hex ->
      let brief_file_opt, desk = extract_stub_meta prompt in
      let observed_source =
        match brief_file_opt with
        | Some p -> "prompt_stub:" ^ Filename.basename p
        | None -> "prompt_stub" in
      (match lookup_prepared_digest ~prepared_digests ~cycle ~attempt:attempt_opt ~role with
       | Some expected ->
           if hex = expected then Ok true
           else
             let expected_source =
               Printf.sprintf "recorded_prepared_brief(cycle=%d,attempt=%s,role=%s)"
                 cycle (match attempt_opt with Some a -> string_of_int a | None -> "?") role in
             Error {
               dd_expected = expected;
               dd_expected_source = expected_source;
               dd_observed = hex;
               dd_observed_source = observed_source;
             }
       | None ->
           (match brief_i, Backpack.grade_role_of_string role with
            | Some bi, Some gr ->
                let expected = Brief.digest_of (Brief.render ~role:gr ?desk bi) in
                if hex = expected then Ok false
                else
                  let expected_source =
                    Printf.sprintf "recomputed_brief(commit=%s,role=%s,desk=%s)"
                      (Brief.short bi.Brief.commit) role
                      (match desk with Some d -> d | None -> "none") in
                  Error {
                    dd_expected = expected;
                    dd_expected_source = expected_source;
                    dd_observed = hex;
                    dd_observed_source = observed_source;
                  }
            | _ -> Ok false))

let grader_timestamps = function
  | Claude (_, tx) -> (tx.first_ts, tx.last_ts)
  | Pi (_, tx) -> (tx.first_ts, tx.last_ts)
  | Agy (_, tx) -> (tx.first_ts, tx.last_ts)

let grader_session_id = function
  | Pi (path, tx) ->
      let sid = pi_session_id path tx in
      if sid <> "" then Some sid else None
  | Agy (_, tx) -> if tx.conv_id <> "" then Some tx.conv_id else None
  | Claude (path, tx) ->
      let sid = claude_session_id path tx in
      if sid <> "" && sid <> "." && sid <> "/" then Some sid else None

let transport_failure_of = function
  | Pi (_, tx) -> Pi_tx.transport_failure_detail tx
  | Claude _ | Agy _ -> None

let is_clean_empty_verdict = function
  | Pi (_, tx) ->
      Result.is_ok (Pi_tx.check_integrity tx)
      && not (Pi_tx.has_verdict_output tx)
      && Pi_tx.transport_failure_detail tx = None
  | Claude _ | Agy _ -> false

type verify_err = {
  ve_skipped : int;
  ve_reason : string;
  ve_step : int option;
  ve_tool_call_id : string option;
  ve_digest_detail : digest_detail option;
}

let verify_one_grader ?(prepared_digests = []) ~role ?brief_i node (sp : Metrics.grade_span) g =
  let err ?step ?tool_call_id ?digest_detail skipped reason =
    Error { ve_skipped = skipped; ve_reason = reason;
            ve_step = step; ve_tool_call_id = tool_call_id;
            ve_digest_detail = digest_detail } in
  let verify_digest skipped_lines prompt v =
    match check_stub_digest ~prepared_digests ~cycle:sp.g_cycle ~role ~brief_i prompt with
    | Ok prepared_match -> Ok (v, prepared_match)
    | Error dd -> err ~digest_detail:dd skipped_lines "digest_mismatch" in
  match g with
  | Claude (path, tx) ->
      let cost = Claude_tx.cost tx and run = run_of_path path tx in
      let covered r = Claude_tx.parse ?until:(Tx.seconds r.Claude_tx.r_at) (read_file path) in
      (match report_for path tx with
       | Some r ->
           let cut = covered r in
           if cut.bad_usage > 0 then err tx.skipped_lines "bad_usage"
           else if not (Claude_tx.agrees (Claude_tx.cost cut) r) then
             err tx.skipped_lines "report_mismatch"
           else
             verify_digest tx.skipped_lines tx.first_prompt
               (mk_verified ~role ~node ~cycle:sp.g_cycle ~path ~run ~cost ~at:tx.last_ts
                  ~prompt:tx.first_prompt ~events:tx.tool_events ~kind:`Checked
                  ~skipped_lines:tx.skipped_lines)
       | None ->
           if tx.bad_usage > 0 then err tx.skipped_lines "bad_usage"
           else
             verify_digest tx.skipped_lines tx.first_prompt
               (mk_verified ~role ~node ~cycle:sp.g_cycle ~path ~run ~cost ~at:tx.last_ts
                  ~prompt:tx.first_prompt ~events:tx.tool_events ~kind:`Unchecked
                  ~skipped_lines:tx.skipped_lines))
  | Pi (path, tx) ->
      (match Pi_tx.integrity_detail tx with
       | Error (Pi_tx.Bad_usage { step }) ->
           let step = if step > 0 then Some step else None in
           err ?step tx.skipped_lines "bad_usage"
       | Error (Pi_tx.Missing_tool_result { tool_call_id; step }) ->
           let step = if step > 0 then Some step else None in
           err ?step ~tool_call_id tx.skipped_lines "missing_tool_result"
       | Ok () ->
           let cost = Pi_tx.cost tx and run = pi_run_of_path path tx in
           verify_digest tx.skipped_lines tx.first_prompt
             (mk_verified ~role ~node ~cycle:sp.g_cycle ~path ~run ~cost ~at:tx.last_ts
                ~prompt:tx.first_prompt ~events:tx.tool_events ~kind:`Self_checked
                ~skipped_lines:tx.skipped_lines))
  | Agy (path, tx) ->
      if tx.bad_usage > 0 then err tx.skipped_lines "bad_usage"
      else if tx.msgs = [] then err tx.skipped_lines "report_mismatch"
      else
        let cost = Agy_tx.cost tx and run = "agy:" ^ tx.conv_id in
        verify_digest tx.skipped_lines tx.first_prompt
          (mk_verified ~role ~node ~cycle:sp.g_cycle ~path ~run ~cost ~at:tx.last_ts
             ~prompt:tx.first_prompt ~events:tx.tool_events ~kind:`Self_checked
             ~skipped_lines:tx.skipped_lines)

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

let repo_execution_graders () =
  match Backpack.load_opt (current_root ()) with
  | Ok (Some cfg) -> cfg.Backpack.execution_graders
  | Ok None | Error _ -> Backpack.default_execution_graders

let quest_spec_for_cycle ~quest ~commit =
  let qpath = Store.quest_json_path quest in
  let raw_opt =
    match commit with
    | Some sha when sha <> "" -> (
        match git_show sha qpath with
        | Some _ as hit -> hit
        | None -> read_file_opt (Filename.concat (current_root ()) qpath))
    | _ -> read_file_opt (Filename.concat (current_root ()) qpath) in
  match raw_opt with
  | None -> None
  | Some txt -> Result.to_option (Quest_spec.parse_string txt)

let explicit_node_lane_for_cycle ~quest ~node ~commit =
  match quest_spec_for_cycle ~quest ~commit with
  | None -> None
  | Some spec -> (
      match Quest_spec.find_node spec node with
      | Some n when n.lane_explicit -> Some n.lane
      | Some _ | None -> None)

let expected_roles_for_cycle_at ~graders ~quest ~node ~edges ~cycle ~commit =
  let prev_mechanical = Metrics.prev_grade_mechanical ~edges ~cycle in
  let explicit_lane =
    if prev_mechanical then None
    else explicit_node_lane_for_cycle ~quest ~node ~commit in
  Metrics.expected_roles_for_cycle ~graders ~explicit_lane ~prev_mechanical

let diagnose_near_miss ~node ~role ~expected_roles (sp : Metrics.grade_span) all_graders =
  let mk ~reason ?g () =
    let (attempt, digest) =
      match g with
      | Some g -> extract_attempt_and_digest (grader_prompt g)
      | None -> (None, None) in
    Metrics.mk_role_join ~cycle:sp.g_cycle ~role
      ~status:"unmeasured" ~claimants:0 ~reason ?attempt ?digest
      ?session:(Option.bind g grader_session_id) () in
  let same_role =
    List.filter (fun g -> grader_role ~node ~cycle:sp.g_cycle g = role) all_graders in
  let time_miss =
    List.find_opt (fun g ->
        let prompt = grader_prompt g in
        let (first_ts, last_ts) = grader_timestamps g in
        Tx.prompt_names_grade prompt ~node ~commit:sp.g_commit
        && not (Tx.span_in_window ~first_ts ~last_ts ~handed_at:sp.handed_at ~graded_at:sp.graded_at))
      same_role in
  match time_miss with
  | Some g -> mk ~reason:"time_window" ~g ()
  | None ->
      let commit_miss =
        List.find_opt (fun g ->
            let prompt = grader_prompt g in
            let (first_ts, last_ts) = grader_timestamps g in
            Tx.span_in_window ~first_ts ~last_ts ~handed_at:sp.handed_at ~graded_at:sp.graded_at
            && Tx.has_word prompt node
            && not (Tx.prompt_names_grade prompt ~node ~commit:sp.g_commit))
          same_role in
      (match commit_miss with
       | Some g -> mk ~reason:"commit_mismatch" ~g ()
       | None ->
           let role_miss =
             List.find_opt (fun g ->
                 let prompt = grader_prompt g in
                 let (first_ts, last_ts) = grader_timestamps g in
                 let g_role = grader_role ~node ~cycle:sp.g_cycle g in
                 g_role <> role
                 && not (List.mem g_role expected_roles)
                 && Tx.prompt_names_grade prompt ~node ~commit:sp.g_commit
                 && Tx.span_in_window ~first_ts ~last_ts ~handed_at:sp.handed_at ~graded_at:sp.graded_at)
               all_graders in
           (match role_miss with
            | Some g -> mk ~reason:"role_mismatch" ~g ()
            | None -> mk ~reason:"missing_transcript" ()))

let grade_pass_with ?(expected_roles = []) ?expected_roles_for_span
    ?(prepared = empty_prepared_evidence) ~brief_inputs q node edges graders =
  let spans = Metrics.grade_spans edges in
  List.fold_left (fun (batch, traces, (t : Metrics.tally)) (sp : Metrics.grade_span) ->
      let t = { t with grades = t.grades + 1 } in
      let all_graders = Lazy.force graders in
      let by_role = claimants_by_role ~quest:q all_graders ~node sp in
      let span_expected =
        match expected_roles_for_span with
        | Some f -> f sp
        | None -> expected_roles in
      let roles_to_check = Metrics.sort_roles (span_expected @ List.map fst by_role) in
      let brief_i_lazy = lazy (brief_inputs sp) in
      let (vrs_rev, issues_rev, skipped_delta, has_mismatched, has_ambiguous) =
        List.fold_left
          (fun (v_acc, i_acc, sl_acc, mis_acc, amb_acc) role ->
            let raw_claimants = Option.value (List.assoc_opt role by_role) ~default:[] in
            let clean_empty, non_empty =
              List.partition is_clean_empty_verdict raw_claimants in
            let transport_failed, remaining =
              List.fold_left (fun (tf_acc, rem_acc) g ->
                  match transport_failure_of g with
                  | Some tf -> ((g, tf) :: tf_acc, rem_acc)
                  | None -> (tf_acc, g :: rem_acc))
                ([], []) non_empty in
            let transport_failed = List.rev transport_failed in
            let remaining = List.rev remaining in
            let i_acc =
              List.fold_left (fun acc g ->
                  let (attempt, digest) = extract_attempt_and_digest (grader_prompt g) in
                  Metrics.mk_role_join ~cycle:sp.g_cycle ~role
                    ~status:"empty_verdict" ~claimants:1
                    ~claimant_status:"empty_verdict"
                    ?attempt ?digest ?session:(grader_session_id g) () :: acc)
                i_acc clean_empty in
            let mk_tf_rj ~status (g, (tf_reason, tf_step, tf_tcid)) =
              let (attempt, digest) = extract_attempt_and_digest (grader_prompt g) in
              Metrics.mk_role_join ~cycle:sp.g_cycle ~role
                ~status ~claimants:1
                ~claimant_status:"transport_failed"
                ~reason:tf_reason ?attempt ?digest
                ?session:(grader_session_id g)
                ?step:tf_step ?tool_call_id:tf_tcid () in
            let mk_mismatched_rj g (ve : verify_err) =
              let (attempt, digest) = extract_attempt_and_digest (grader_prompt g) in
              let expected_digest = Option.map (fun d -> d.dd_expected) ve.ve_digest_detail in
              let expected_digest_source = Option.map (fun d -> d.dd_expected_source) ve.ve_digest_detail in
              let observed_digest = Option.map (fun d -> d.dd_observed) ve.ve_digest_detail in
              let observed_digest_source = Option.map (fun d -> d.dd_observed_source) ve.ve_digest_detail in
              Metrics.mk_role_join ~cycle:sp.g_cycle ~role
                ~status:"mismatched" ~claimants:1
                ~claimant_status:"mismatched"
                ~reason:ve.ve_reason ?attempt ?digest
                ?session:(grader_session_id g)
                ?step:ve.ve_step ?tool_call_id:ve.ve_tool_call_id
                ?expected_digest ?expected_digest_source
                ?observed_digest ?observed_digest_source () in
            let inspect_claimant brief_i g : Metrics.role_claimant =
              let (rc_attempt, rc_digest) = extract_attempt_and_digest (grader_prompt g) in
              let rc_session = grader_session_id g in
              match verify_one_grader ~prepared_digests:prepared.pe_digests ~role ~brief_i node sp g with
              | Ok _ ->
                  { Metrics.rc_session; rc_attempt; rc_status = "verified";
                    rc_reason = None; rc_digest;
                    rc_expected_digest = None; rc_expected_digest_source = None;
                    rc_observed_digest = None; rc_observed_digest_source = None;
                    rc_step = None; rc_tool_call_id = None }
              | Error ve ->
                  { Metrics.rc_session; rc_attempt; rc_status = "mismatched";
                    rc_reason = Some ve.ve_reason; rc_digest;
                    rc_expected_digest = Option.map (fun d -> d.dd_expected) ve.ve_digest_detail;
                    rc_expected_digest_source = Option.map (fun d -> d.dd_expected_source) ve.ve_digest_detail;
                    rc_observed_digest = Option.map (fun d -> d.dd_observed) ve.ve_digest_detail;
                    rc_observed_digest_source = Option.map (fun d -> d.dd_observed_source) ve.ve_digest_detail;
                    rc_step = ve.ve_step; rc_tool_call_id = ve.ve_tool_call_id } in
            let remaining =
              match remaining with
              | _ :: _ :: _ ->
                  (match List.assoc_opt (sp.g_cycle, role) prepared.pe_consumed with
                   | Some cids when cids <> [] ->
                       let hit = List.filter (fun g ->
                           match grader_session_id g with
                           | Some sid -> List.mem sid cids
                           | None -> false) remaining in
                       if hit <> [] then hit else remaining
                   | _ -> remaining)
              | _ -> remaining in
            match remaining with
            | [] ->
                if transport_failed <> [] then
                  let i_acc =
                    List.fold_left (fun acc item -> mk_tf_rj ~status:"mismatched" item :: acc)
                      i_acc transport_failed in
                  (v_acc, i_acc, sl_acc, true, amb_acc)
                else
                  let rj =
                    if clean_empty <> [] then
                      Metrics.mk_role_join ~cycle:sp.g_cycle ~role
                        ~status:"unmeasured" ~claimants:0 ()
                    else
                      diagnose_near_miss ~node ~role ~expected_roles:span_expected sp all_graders in
                  (v_acc, rj :: i_acc, sl_acc, mis_acc, amb_acc)
            | [ g ] -> (
                let i_acc =
                  List.fold_left (fun acc item -> mk_tf_rj ~status:"transport_failed" item :: acc)
                    i_acc transport_failed in
                let brief_i = Lazy.force brief_i_lazy in
                match verify_one_grader ~prepared_digests:prepared.pe_digests ~role ~brief_i node sp g with
                | Ok (v, pm) -> ((v, pm) :: v_acc, i_acc, sl_acc + v.vr_skipped_lines, mis_acc, amb_acc)
                | Error ve ->
                    (v_acc, mk_mismatched_rj g ve :: i_acc, sl_acc + ve.ve_skipped, true, amb_acc))
            | gs ->
                let i_acc =
                  List.fold_left (fun acc item -> mk_tf_rj ~status:"transport_failed" item :: acc)
                    i_acc transport_failed in
                let brief_i = Lazy.force brief_i_lazy in
                let details = List.map (inspect_claimant brief_i) gs in
                let rj =
                  Metrics.mk_role_join ~cycle:sp.g_cycle ~role
                    ~status:"ambiguous" ~claimants:(List.length gs)
                    ~claimant_details:details () in
                (v_acc, rj :: i_acc, sl_acc, mis_acc, true))
          ([], [], 0, false, false) roles_to_check in
      let vrs_pairs = List.rev vrs_rev in
      let vrs = List.map fst vrs_pairs in
      let issues = List.rev issues_rev in
      let t = { t with skipped_lines = t.skipped_lines + skipped_delta;
                       role_joins = t.role_joins @ issues } in
      match vrs with
      | first :: rest ->
          let (cost, run, at) = aggregate_role_costs first rest in
          let t =
            if List.for_all (fun v -> v.vr_kind = `Checked) vrs then { t with checked = t.checked + 1 }
            else if List.exists (fun v -> v.vr_kind = `Unchecked) vrs then { t with unchecked = t.unchecked + 1 }
            else { t with self_checked = t.self_checked + 1 } in
          let brief_i = Lazy.force brief_i_lazy in
          let t =
            List.fold_left (fun acc (v, pm) -> brief_check_inputs ~prepared_match:pm brief_i v.vr_prompt acc) t vrs_pairs in
          let new_traces = List.map (fun v -> v.vr_trace) vrs in
          let role_names = List.map (fun v -> v.vr_role) vrs in
          (batch @ grade_samples q node sp ~run ~at ~roles:(List.length vrs) ~role_names cost,
           List.rev_append new_traces traces,
           t)
      | [] ->
          let t =
            if has_mismatched then { t with mismatched = t.mismatched + 1 }
            else if has_ambiguous then { t with ambiguous = t.ambiguous + 1 }
            else { t with owner_graded = t.owner_graded + 1 } in
          (batch, traces, t)) ([], [], Metrics.zero) spans

let grade_pass q node edges graders =
  let graders_cfg = repo_execution_graders () in
  let prepared = prepared_evidence_of_text (node_text q node) in
  let expected_roles_for_span (sp : Metrics.grade_span) =
    let commit = if sp.g_commit = "" then None else Some sp.g_commit in
    expected_roles_for_cycle_at ~graders:graders_cfg ~quest:q ~node ~edges
      ~cycle:sp.g_cycle ~commit in
  let brief_inputs (sp : Metrics.grade_span) =
    Brief.inputs ~quest:q ~node ~cycle:sp.g_cycle ~commit:sp.g_commit ~upto:(Some sp.handed_at) in
  grade_pass_with ~expected_roles_for_span ~prepared ~brief_inputs q node edges graders

(* ---------- author windows (scrape.2 + agy.1) ---------- *)

let main_files dir =
  let (entries, ws) = probe_dir_entries dir in
  (entries
   |> List.filter (fun f -> Filename.check_suffix f ".jsonl")
   |> List.map (Filename.concat dir),
   ws)

type author_session =
  | Claude_s of string * Claude_tx.session
  | Agy_s of string * Agy_tx.tx
  | Pi_s of string * Pi_tx.tx

let session_key = function
  | Claude_s (_, s) -> "claude:" ^ s.s_id
  | Agy_s (_, tx) -> "agy:" ^ tx.conv_id
  | Pi_s (path, tx) -> pi_run_of_path path tx

let session_id_of = function
  | Claude_s (_, s) -> s.s_id
  | Agy_s (_, tx) -> tx.conv_id
  | Pi_s (path, tx) -> pi_session_id path tx

let session_overlaps ~from ~upto = function
  | Pi_s (_, px) -> Pi_tx.overlaps ~from ~upto px
  | Claude_s (_, cs) ->
      List.exists (fun (t, _) -> t >= from && t < upto +. 1.) cs.s_marks
      || List.exists (fun (e : Tx.tool_event) ->
             e.te_start < upto +. 1. && Float.max e.te_start e.te_end >= from) cs.s_events
  | Agy_s (_, ax) ->
      List.exists (fun t -> t >= from && t < upto +. 1.) ax.stamps
      || List.exists (fun (a, b) -> a < upto +. 1. && Float.max a b >= from) ax.tool_spans

let session_casts s ~quest ~node ~commit ~from ~upto =
  match s with
  | Claude_s (_, cs) -> Claude_tx.casts_handoff cs ~quest ~node ~commit ~from ~upto
  | Agy_s (_, ax) -> Agy_tx.casts_handoff ax ~quest ~node ~commit ~from ~upto
  | Pi_s (_, px) -> Pi_tx.casts_handoff px ~quest ~node ~commit ~from ~upto

(* Match one author span to its owning session(s).
   When the handoff ledger event bound a sanitized PI_SESSION_ID, match strictly
   by session_id + time overlap with zero fallback to legacy casts_handoff (#110).
   Legacy spans (a_session_id = None) continue using casts_handoff/helper matching. *)
let match_author_sessions ~quest ~node ~(sp : Metrics.author_span) ~from ~upto ~children sessions =
  match sp.a_session_id with
  | Some sid ->
      List.filter_map (fun s ->
          if session_id_of s = sid && session_overlaps ~from ~upto s
          then Some (s, None)
          else None) sessions
  | None ->
      let claims s =
        let regular =
          if session_casts s ~quest ~node ~commit:sp.a_commit ~from ~upto then [s, None]
          else [] in
        (* Keep each dispatch distinct, even within a single session. *)
        match s with
        | Pi_s (_, tx) ->
            Pi_tx.helper_handoff_steps tx ~children ~quest ~node ~cycle:sp.a_cycle
              ~commit:sp.a_commit ~upto
            |> List.fold_left (fun acc step -> (s, Some step) :: acc) regular
        | _ -> regular in
      List.concat_map claims sessions

let diagnose_author_miss ~(sp : Metrics.author_span) sessions =
  match sp.a_session_id with
  | None -> "unbound"
  | Some sid ->
      if List.exists (fun s -> session_id_of s = sid) sessions then "time_window"
      else "session_not_found"

(* Every handoff of the quest, in time order, finds the one session
   that cast it; each session's windows are then assigned together so
   no message is counted twice. Returns per node (samples, traces, tally). *)
let author_pass q all sessions =
  let secs ts = Option.value (Tx.seconds ts) ~default:0. in
  let spans =
    List.sort_uniq compare (List.map fst all)
    |> List.concat_map (fun n -> List.map (fun s -> (n, s)) (Metrics.author_spans ~node:n all))
    |> List.stable_sort (fun (_, (a : Metrics.author_span)) (_, b) -> compare a.a_upto b.a_upto) in
  let children = List.filter_map (function Pi_s (_, tx) -> Some tx | _ -> None) sessions in
  let found = List.map (fun (n, (sp : Metrics.author_span)) ->
      match Tx.seconds sp.a_from, Tx.seconds sp.a_upto with
      | Some from, Some upto ->
          (n, sp, match_author_sessions ~quest:q ~node:n ~sp ~from ~upto ~children sessions)
      | _ -> (n, sp, [])) spans in
  let per_session = Hashtbl.create 4 and helper_steps = Hashtbl.create 4 in
  List.iter (fun (n, (sp : Metrics.author_span), ss) -> match ss with
      | [ s, step ] ->
          let k = session_key s in
          let key = n ^ "|" ^ string_of_int sp.a_cycle ^ "|" ^ sp.a_upto in
          Option.iter (fun i -> Hashtbl.replace helper_steps key i) step;
          let prev = Option.value (Hashtbl.find_opt per_session k) ~default:(s, []) in
          Hashtbl.replace per_session k (s, snd prev @ [ (key, secs sp.a_from, secs sp.a_upto) ])
      | _ -> ()) found;
  let assigned_c = Hashtbl.create 16 and assigned_a = Hashtbl.create 16 and assigned_p = Hashtbl.create 16 in
  Hashtbl.iter (fun _ (s, windows) -> match s with
      | Claude_s (p, cs) ->
          List.iter (fun (w : Claude_tx.window_spend) -> Hashtbl.replace assigned_c w.w_key (p, cs, w))
            (Claude_tx.assign cs windows)
      | Agy_s (p, ax) ->
          List.iter (fun (w : Agy_tx.window_spend) -> Hashtbl.replace assigned_a w.w_key (p, ax, w))
            (Agy_tx.assign ax windows)
      | Pi_s (p, px) ->
          List.iter (fun (w : Pi_tx.window_spend) -> Hashtbl.replace assigned_p w.w_key (p, px, w))
            (Pi_tx.assign ~helper_step:(Hashtbl.find_opt helper_steps) px windows)) per_session;
  let blocked_by_node = Hashtbl.create 8 in
  List.sort_uniq compare (List.map fst all)
  |> List.iter (fun n ->
         let node_edges =
           List.filter_map (fun (m, e) -> if m = n then Some e else None) all in
         Hashtbl.replace blocked_by_node n (Metrics.blocked_intervals node_edges));
  let wall_without_blocked n (sp : Metrics.author_span) =
    let blocked = Option.value (Hashtbl.find_opt blocked_by_node n) ~default:[] in
    Metrics.subtract_blocked_s ~blocked ~from:(secs sp.a_from) ~upto:(secs sp.a_upto) in
  let out = Hashtbl.create 8 in
  let add n (batch, trs, (t : Metrics.tally)) =
    let (b0, tr0, t0) = Option.value (Hashtbl.find_opt out n) ~default:([], [], Metrics.zero) in
    Hashtbl.replace out n (b0 @ batch, tr0 @ trs,
      { t0 with handoffs = t0.handoffs + t.handoffs; authored = t0.authored + t.authored;
                author_missing = t0.author_missing + t.author_missing;
                author_ambiguous = t0.author_ambiguous + t.author_ambiguous;
                author_bad_usage = t0.author_bad_usage + t.author_bad_usage;
                author_joins = t0.author_joins @ t.author_joins }) in
  let emit_author n (sp : Metrics.author_span) ~run ~path (c : Tx.cost) ~t_wall ~t_active ~t_tool events user_steps =
    let mkf m v = { Metrics.metric = "author." ^ m; quest = q; node = n; cycle = sp.a_cycle;
                    run; model = c.model; value = v; at = sp.a_upto;
                    source = Metrics.author_window.c_name } in
    let mk m v = mkf m (float_of_int v) in
    let tr = { Tx.jt_node = n; jt_cycle = sp.a_cycle; jt_role = "author"; jt_path = path;
               jt_run = run; jt_model = c.model; jt_context_end = c.context_end; jt_turns = c.turns;
               jt_tool_errors = c.tool_errors; jt_events = events; jt_user_steps = user_steps } in
    ([ mk "tool_calls" c.tool_calls; mk "tokens_in" c.tokens_in; mk "tokens_out" c.tokens_out;
       mk "tokens_cache_read" c.tokens_cache_read; mk "tokens_cache_write" c.tokens_cache_write;
       mkf "wall_s" t_wall; mkf "active_s" t_active; mkf "tool_s" t_tool;
       mk "tool_errors" c.tool_errors; mk "turns" c.turns ], [ tr ]) in
  let mk_aj (sp : Metrics.author_span) ~status ~reason ~claimants =
    { Metrics.aj_cycle = sp.a_cycle; aj_status = status; aj_reason = reason;
      aj_claimants = claimants; aj_session = sp.a_session_id } in
  let add_single_miss n (sp : Metrics.author_span) one ~bad =
    if bad then
      add n ([], [], { one with author_bad_usage = 1;
                       author_joins = [ mk_aj sp ~status:"bad_usage" ~reason:None ~claimants:1 ] })
    else
      add n ([], [], { one with author_missing = 1;
                       author_joins = [ mk_aj sp ~status:"missing" ~reason:(Some "empty_window") ~claimants:1 ] }) in
  List.iter (fun (n, (sp : Metrics.author_span), ss) ->
      let one = { Metrics.zero with handoffs = 1 } in
      match ss with
      | [] ->
          let reason =
            match Tx.seconds sp.a_from, Tx.seconds sp.a_upto with
            | Some _, Some _ -> diagnose_author_miss ~sp sessions
            | _ -> if sp.a_session_id = None then "unbound" else "time_window" in
          add n ([], [], { one with author_missing = 1;
                           author_joins = [ mk_aj sp ~status:"missing" ~reason:(Some reason) ~claimants:0 ] })
      | _ :: _ :: _ as gs ->
          add n ([], [], { one with author_ambiguous = 1;
                           author_joins = [ mk_aj sp ~status:"ambiguous" ~reason:None ~claimants:(List.length gs) ] })
      | [ Claude_s _, _ ] ->
          let key = n ^ "|" ^ string_of_int sp.a_cycle ^ "|" ^ sp.a_upto in
          let (path, cs, (w : Claude_tx.window_spend)) = Hashtbl.find assigned_c key in
          if w.w_bad > 0 || w.w_msgs = [] then add_single_miss n sp one ~bad:(w.w_bad > 0)
          else
            let c = Claude_tx.author_cost ~tool_errors:w.w_errors w.w_msgs w.w_tools in
            let tm = Claude_tx.window_times cs ~from:(secs sp.a_from) ~upto:(secs sp.a_upto) in
            let batch, trs = emit_author n sp ~run:("claude:" ^ cs.s_id) ~path c
              ~t_wall:(wall_without_blocked n sp) ~t_active:tm.t_active ~t_tool:tm.t_tool w.w_events w.w_user_steps in
            add n (batch, trs, { one with authored = 1 })
      | [ Agy_s _, _ ] ->
          let key = n ^ "|" ^ string_of_int sp.a_cycle ^ "|" ^ sp.a_upto in
          let (path, ax, (w : Agy_tx.window_spend)) = Hashtbl.find assigned_a key in
          if w.w_bad > 0 || w.w_msgs = [] then add_single_miss n sp one ~bad:(w.w_bad > 0)
          else
            let c = Agy_tx.author_cost w.w_msgs w.w_tools w.w_errors in
            let tm = Agy_tx.window_times ax ~from:(secs sp.a_from) ~upto:(secs sp.a_upto) in
            let batch, trs = emit_author n sp ~run:("agy:" ^ ax.conv_id) ~path c
              ~t_wall:(wall_without_blocked n sp) ~t_active:tm.t_active ~t_tool:tm.t_tool w.w_events w.w_user_steps in
            add n (batch, trs, { one with authored = 1 })
      | [ Pi_s _, _ ] ->
          let key = n ^ "|" ^ string_of_int sp.a_cycle ^ "|" ^ sp.a_upto in
          let (path, px, (w : Pi_tx.window_spend)) = Hashtbl.find assigned_p key in
          if w.w_bad > 0 || w.w_entries = [] then add_single_miss n sp one ~bad:(w.w_bad > 0)
          else
            let c = Pi_tx.author_cost w.w_entries w.w_tools w.w_errors in
            let tm = Pi_tx.window_times px ~from:(secs sp.a_from) ~upto:(secs sp.a_upto) in
            let batch, trs = emit_author n sp ~run:(pi_run_of_path path px) ~path c
              ~t_wall:(wall_without_blocked n sp) ~t_active:tm.t_active ~t_tool:tm.t_tool w.w_events w.w_user_steps in
            add n (batch, trs, { one with authored = 1 })) found;
  out

let collect_dir_files f dirs =
  let (fs_rev, ws_rev) =
    List.fold_left (fun (acc_f, acc_w) d ->
        let (fs, ws) = f d in
        (List.rev_append fs acc_f, List.rev_append ws acc_w))
      ([], []) dirs in
  (List.rev fs_rev, dedup_warnings (List.rev ws_rev))

(* ---------- shared session-file discovery & human-turn loaders (Ticket #91) ---------- *)

type session_file = {
  sf_sid : string;
  sf_harness : string;
  sf_path : string;
  sf_mtime : float;
}

let file_mtime p = try (Unix.stat p).Unix.st_mtime with Unix.Unix_error _ -> 0.

let list_all_session_files_in ~ds ~pds ~ads =
  let (agy_pairs, w_agy) = collect_dir_files agy_files ads in
  let agy =
    List.map (fun (conv, p) ->
        { sf_sid = conv; sf_harness = "agy"; sf_path = p; sf_mtime = file_mtime p })
      agy_pairs in
  let (claude_paths, w_cl) = collect_dir_files main_files ds in
  let claude =
    List.map (fun p ->
        { sf_sid = stem_of_jsonl p; sf_harness = "claude"; sf_path = p; sf_mtime = file_mtime p })
      claude_paths in
  let (pi_paths, w_pi) = collect_dir_files pi_files pds in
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
  (files, dedup_warnings (w_agy @ w_cl @ w_pi))

let list_all_session_files ~dirs ~pi_dirs ~agy_dirs =
  let (ds, pds, ads, dir_ws) = resolve_dirs ~dirs ~pi_dirs ~agy_dirs in
  let (files, scan_ws) = list_all_session_files_in ~ds ~pds ~ads in
  (files, dedup_warnings (dir_ws @ scan_ws))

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
  match pick_session_file ~sid files with
  | Some _ as hit -> (hit, ws)
  | None when pi_dirs = [] && sid <> "" && sid <> "latest" ->
      let (hits, extra_ws) = bound_pi_session_files ~missing_sids:[ sid ] in
      let sf_opt =
        match hits with
        | p :: _ -> Some { sf_sid = pi_sid_of_path p; sf_harness = "pi"; sf_path = p; sf_mtime = file_mtime p }
        | [] -> None in
      (sf_opt, dedup_warnings (ws @ extra_ws))
  | None -> (None, ws)

let read_full_text_opt path =
  let full = Filename.concat (Filename.dirname path) "transcript_full.jsonl" in
  read_file_opt full

let read_interactions_of_file sf =
  match read_file_opt sf.sf_path with
  | None -> []
  | Some text ->
      (match sf.sf_harness with
       | "agy" ->
           let full_text = read_full_text_opt sf.sf_path in
           Agy_tx.parse_interactions ?full_text text
       | "claude" -> Claude_tx.parse_interactions text
       | "pi" -> Pi_tx.parse_interactions text
       | _ -> [])

let is_cold_subagent_turns (turns : Tx.human_turn list) =
  match turns with
  | first :: _ -> Tx.is_cold_subagent_prompt first.Tx.ht_human_said
  | [] -> false

let load_session_human_turns ?(dirs = []) ?(pi_dirs = []) ?(agy_dirs = []) ~session_id () =
  let sid = String.trim session_id in
  if sid = "" then ([], [])
  else
    let (sf_opt, ws) = find_session_file ~sid ~dirs ~pi_dirs ~agy_dirs in
    match sf_opt with
    | None -> ([], ws)
    | Some sf ->
        let turns = read_interactions_of_file sf in
        if is_cold_subagent_turns turns then ([], ws)
        else (turns, ws)

let load_all_inputs ?(bound_pi_fallback = false) ~edges ~dirs ~pi_dirs ~agy_dirs () =
  let min_mtime =
    let stamps = List.concat_map (fun (_, es) -> List.filter_map (fun (e : Metrics.edge) -> Tx.seconds e.e_ts) es) edges in
    match stamps with [] -> None | x :: xs -> Some (List.fold_left Float.min x xs) in
  (* Probe all directory listings eagerly before lazy file parsing so
     W_TRANSCRIPT_UNREADABLE warnings are never dropped on 0-grade quests. *)
  let (agy_paths, w_agy) = collect_dir_files (agy_files ?min_mtime) agy_dirs in
  let (sub_paths, w_sub) = collect_dir_files subagent_files dirs in
  let (base_pi_paths, w_pi) = collect_dir_files pi_files pi_dirs in
  let (extra_pi_paths, w_pi_extra) =
    if not bound_pi_fallback then ([], [])
    else
      let needed_sids =
        edges
        |> List.concat_map (fun (_, es) ->
               List.filter_map (fun (e : Metrics.edge) ->
                   if e.e_edge = "handoff" then e.e_session_id else None) es)
        |> List.sort_uniq String.compare in
      let loaded_sids = List.map pi_sid_of_path base_pi_paths in
      let missing_sids = List.filter (fun s -> not (List.mem s loaded_sids)) needed_sids in
      bound_pi_session_files ~missing_sids in
  let pi_paths = List.sort_uniq String.compare (base_pi_paths @ extra_pi_paths) in
  let (main_paths, w_main) = collect_dir_files main_files dirs in
  let warnings = dedup_warnings (w_agy @ w_sub @ w_pi @ w_pi_extra @ w_main) in
  let agy_parsed = lazy (
    List.map (fun ((_, path) as pair) -> (path, parse_agy_file pair)) agy_paths) in
  let pi_parsed = lazy (
    List.map (fun f -> (f, Pi_tx.parse (read_file f))) pi_paths) in
  let graders = lazy (
    (List.map (fun f -> Claude (f, Claude_tx.parse (read_file f))) sub_paths)
    @ (Lazy.force pi_parsed |> List.map (fun (p, tx) -> Pi (p, tx)))
    @ (Lazy.force agy_parsed |> List.map (fun (p, tx) -> Agy (p, tx)))) in
  let sessions =
    (List.map (fun f -> Claude_s (f, Claude_tx.parse_session (read_file f))) main_paths)
    @ (Lazy.force pi_parsed |> List.map (fun (p, tx) -> Pi_s (p, tx)))
    @ (Lazy.force agy_parsed |> List.map (fun (p, tx) -> Agy_s (p, tx))) in
  (graders, sessions, warnings)

(* Reusable read-only trace join for Warden Layer 2 (zero writes). *)
let joined_traces ?(bound_pi_fallback = false) q ~dirs ~pi_dirs ~agy_dirs =
  let nodes = Store.list_nodes q in
  let edges = List.map (fun n -> (n, Metrics.edges_of_text (node_text q n))) nodes in
  let all = List.concat_map (fun (n, es) -> List.map (fun e -> (n, e)) es) edges in
  let graders, sessions, warnings =
    load_all_inputs ~bound_pi_fallback ~edges ~dirs ~pi_dirs ~agy_dirs () in
  let authors = author_pass q all sessions in
  let traces =
    List.concat_map (fun (node, es) ->
        let _, g_trs, _ = grade_pass q node es graders in
        let _, a_trs, _ = Option.value (Hashtbl.find_opt authors node) ~default:([], [], Metrics.zero) in
        List.rev g_trs @ a_trs)
      edges in
  (traces, warnings)

let scrape ?(bound_pi_fallback = false) q ~dirs ~pi_dirs ?(agy_dirs = []) () =
  let nodes = Store.list_nodes q in
  let edges = List.map (fun n -> (n, Metrics.edges_of_text (node_text q n))) nodes in
  let all = List.concat_map (fun (n, es) -> List.map (fun e -> (n, e)) es) edges in
  let graders, sessions, warnings =
    load_all_inputs ~bound_pi_fallback ~edges ~dirs ~pi_dirs ~agy_dirs () in
  let authors = author_pass q all sessions in
  let res =
    List.map (fun (node, es) ->
        let gb, _, gt = grade_pass q node es graders in
        let ab, _, (at : Metrics.tally) = Option.value (Hashtbl.find_opt authors node) ~default:([], [], Metrics.zero) in
        let batch = gb @ ab in
        let written, skipped = if batch = [] then (0, 0) else append q node batch in
        (node, { gt with written; skipped; handoffs = at.handoffs; authored = at.authored;
                         author_missing = at.author_missing; author_ambiguous = at.author_ambiguous;
                         author_bad_usage = at.author_bad_usage;
                         author_joins = at.author_joins }))
      edges in
  (res, warnings)

(* ---------- views ---------- *)

let num v = if Float.is_integer v && Float.abs v < 1e15 then `Int (int_of_float v) else `Float v

(* nodes -> cycles -> grade|author|timing|coverage -> fields; grade and author
   carry their model and run, timing (derived from the ledger) none;
   grade.role.* rows are projected into coverage and filtered out of .grade. *)
let node_view ?(coverage_by_cycle = []) samples =
  let cycles =
    List.sort_uniq compare
      (List.map (fun (s : Metrics.sample) -> s.cycle) samples
       @ List.map fst coverage_by_cycle) in
  `Assoc [ ("cycles", `Assoc (List.map (fun c ->
       let in_c =
         List.filter (fun (s : Metrics.sample) ->
             s.cycle = c && not (Metrics.is_grade_role_metric s.metric)) samples in
       let kinds = List.sort_uniq compare (List.map (fun (s : Metrics.sample) ->
           List.hd (String.split_on_char '.' s.metric)) in_c) in
       let kind_fields =
         List.map (fun k ->
           let mine = List.filter (fun (s : Metrics.sample) ->
               String.starts_with ~prefix:(k ^ ".") s.metric) in_c in
           let field (s : Metrics.sample) =
             (String.sub s.metric (String.length k + 1) (String.length s.metric - String.length k - 1), num s.value) in
           let first = List.hd mine in
           if k = "cycle" then ("timing", `Assoc (List.map field mine))
           else (k, `Assoc (List.map field mine @ [ ("model", json_str first.model); ("run", json_str first.run) ])))
         kinds in
       let cov_fields =
         match List.assoc_opt c coverage_by_cycle with
         | Some cc -> [ ("coverage", Metrics.cycle_coverage_to_json cc) ]
         | None -> [] in
       (string_of_int c, `Assoc (kind_fields @ cov_fields))) cycles)) ]

let coverage_for_node ~graders ~quest ~node ~edges ~samples ~derived =
  let span_commits =
    Metrics.grade_spans edges
    |> List.map (fun (sp : Metrics.grade_span) -> (sp.g_cycle, sp.g_commit)) in
  let handoff_commits =
    edges
    |> List.filter_map (fun (e : Metrics.edge) ->
           if e.e_edge = "handoff" then Some (e.e_cycle, Option.value e.e_commit ~default:"")
           else None) in
  let all_cycles =
    List.sort_uniq Int.compare
      (List.map fst span_commits
       @ List.map fst handoff_commits
       @ List.map (fun (s : Metrics.sample) -> s.cycle) (samples @ derived)) in
  let commit_for c =
    match List.assoc_opt c span_commits with
    | Some sha when sha <> "" -> Some sha
    | _ ->
        (match List.assoc_opt c handoff_commits with
         | Some sha when sha <> "" -> Some sha
         | _ -> None) in
  List.filter_map (fun c ->
      let expected =
        expected_roles_for_cycle_at ~graders ~quest ~node ~edges ~cycle:c
          ~commit:(commit_for c) in
      if expected = [] then None
      else Some (c, Metrics.cycle_coverage ~expected ~samples ~cycle:c))
    all_cycles

let count_partial_grades ~samples coverage_by_cycle =
  let has_grade_in c =
    List.exists (fun (s : Metrics.sample) ->
        s.cycle = c && String.starts_with ~prefix:"grade." s.metric) samples in
  List.fold_left (fun acc (c, (cc : Metrics.cycle_coverage)) ->
      if has_grade_in c && not cc.cc_complete then acc + 1 else acc)
    0 coverage_by_cycle

(* derive.1: per node, the stored samples plus the derived timing, coverage,
   and roll-up; per quest, the roll-up of every node. Nothing derived is
   written: it is computed from samples and ledger at each read. *)
let view q =
  let graders_cfg = repo_execution_graders () in
  let nodes = List.map (fun n ->
      let edges = Metrics.edges_of_text (node_text q n) in
      let samples = read_samples q n in
      let derived = Metrics.derive_timing ~quest:q ~node:n edges in
      let coverage = coverage_for_node ~graders:graders_cfg ~quest:q ~node:n ~edges ~samples ~derived in
      let partial = count_partial_grades ~samples coverage in
      (n, edges, samples, derived, coverage, partial)) (Store.list_nodes q) in
  let all_edges = List.concat_map (fun (_, es, _, _, _, _) -> es) nodes in
  let all_samples = List.concat_map (fun (_, _, ss, _, _, _) -> ss) nodes in
  let total_partial = List.fold_left (fun acc (_, _, _, _, _, p) -> acc + p) 0 nodes in
  `Assoc [ ("ok", `Bool true); ("quest", json_str q);
           ("rollup", Metrics.rollup_json ~partial_grades:total_partial
                        (Metrics.rollup ~edges:all_edges all_samples));
           ("nodes", `Assoc (List.map (fun (n, edges, samples, derived, coverage, partial) ->
                (n, match node_view ~coverage_by_cycle:coverage (samples @ derived) with
                 | `Assoc fs ->
                     `Assoc (fs @ [ ("rollup", Metrics.rollup_json ~partial_grades:partial
                                                 (Metrics.rollup ~edges samples)) ])
                 | v -> v)) nodes)) ]

let scrape_view q ~dirs ~pi_dirs ?(agy_dirs = []) () =
  let bound_pi_fallback = (pi_dirs = []) in
  let (ds, pds, ads, dir_ws) = resolve_dirs ~dirs ~pi_dirs ~agy_dirs in
  let (res, scan_ws) = scrape ~bound_pi_fallback q ~dirs:ds ~pi_dirs:pds ~agy_dirs:ads () in
  let warnings = dedup_warnings (dir_ws @ scan_ws) in
  let warnings_field =
    if warnings = [] then []
    else [ ("warnings", `List (List.map transcript_warning_to_json warnings)) ] in
  (* a number bp3 could not check was not written: a finding, exit 1 *)
  let has_mismatched_role (t : Metrics.tally) =
    List.exists (fun (rj : Metrics.role_join) -> rj.rj_status = "mismatched") t.role_joins in
  let unwritten =
    List.exists (fun (_, (t : Metrics.tally)) ->
        t.mismatched > 0 || has_mismatched_role t || t.author_bad_usage > 0) res in
  (`Assoc ([ ("ok", `Bool (not unwritten)); ("quest", json_str q);
             ("dirs", `List (List.map json_str ds)); ("pi_dirs", `List (List.map json_str pds));
             ("agy_dirs", `List (List.map json_str ads));
             ("nodes", `Assoc (List.map (fun (n, t) -> (n, Metrics.tally_json t)) res)) ]
           @ warnings_field),
   if unwritten then 1 else 0)
