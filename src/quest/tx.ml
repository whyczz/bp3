(* Shared transcript core (fast-agy-induct agy.1): harness-neutral
   usage, cost, tool-event traces, timestamp math, interval union, and
   join helpers used by Claude_tx, Pi_tx, Agy_tx, Metrics_io, and
   Warden Layer 2. Pure: text/records in, facts out. *)

type usage = { input : int; output : int; cache_read : int; cache_write : int }

type cost = {
  wall_s : float; active_s : float; tool_calls : int; context_end : int;
  tokens_in : int; tokens_out : int; tokens_cache_read : int; tokens_cache_write : int;
  model : string;
  tool_s : float;   (* union of paired tool spans *)
  tool_errors : int;
  turns : int;
}

(* Compact tool execution record kept for Warden Layer 2 session-trace
   plugs (retry loops, mid-cycle check-full spam, context bloat). *)
type tool_event = {
  te_name : string;
  te_cmd_head : string;
  te_error : bool;
  te_start : float;
  te_end : float;
  te_step : int;
  te_turn : int;
}

type joined_trace = {
  jt_node : string;
  jt_cycle : int;
  jt_role : string;   (* "grade" | "author" | "session" *)
  jt_path : string;
  jt_run : string;
  jt_model : string;
  jt_context_end : int;
  jt_turns : int;
  jt_tool_errors : int;
  jt_events : tool_event list;
  jt_user_steps : (int * float) list;  (* (step_or_line, epoch_s) of mid-window human inputs *)
}

(* Compact full-session human interaction turn & drill-down step records
   (warden-planned-gates session.1). *)
type human_turn = {
  ht_step : int;
  ht_ts : float;
  ht_iso : string;
  ht_source : string;      (* "user_input" | "ask_question" *)
  ht_agent_asked : string; (* bounded <= 300 chars *)
  ht_human_said : string;  (* bounded <= 1000 chars *)
  ht_nearby_edges : string list;
}

type query_step = {
  qs_step : int;
  qs_ts : string;
  qs_role : string;        (* "user" | "assistant" | "tool_call" | "tool_result" | "system" *)
  qs_text : string;        (* bounded <= 2000 chars *)
}

let collapse_ws s =
  let n = String.length s in
  let buf = Buffer.create (min n 256) in
  let in_ws = ref true in
  for i = 0 to n - 1 do
    match s.[i] with
    | ' ' | '\t' | '\r' | '\n' ->
        if not !in_ws then begin
          Buffer.add_char buf ' ';
          in_ws := true
        end
    | c ->
        Buffer.add_char buf c;
        in_ws := false
  done;
  let out = Buffer.contents buf in
  let m = String.length out in
  if m > 0 && out.[m - 1] = ' ' then String.sub out 0 (m - 1) else out

let clip ~max_chars s =
  let max_chars = max 0 max_chars in
  let clean = collapse_ws s in
  let n = String.length clean in
  if n <= max_chars then clean
  else if max_chars <= 3 then String.sub clean 0 max_chars
  else String.sub clean 0 (max_chars - 3) ^ "..."

let strip_agy_tool_headers s =
  String.split_on_char '\n' s
  |> List.filter (fun ln ->
         let t = String.trim ln in
         not (String.starts_with ~prefix:"Created At:" t
              || String.starts_with ~prefix:"Completed At:" t))
  |> String.concat "\n"
  |> String.trim

let extract_edge_tag cmd =
  let toks =
    String.split_on_char ' ' (collapse_ws cmd)
    |> List.filter (fun t -> t <> "") in
  let is_help_tok t = t = "-h" || t = "--help" in
  let is_quest_verb t =
    List.mem t [ "c"; "create"; "r"; "read"; "u"; "update"; "d"; "delete" ] in
  let is_help_or_show t = is_help_tok t || t = "--show" in
  let rec go = function
    | "e" :: edge :: _ when List.mem edge Names.all_edges -> Some edge
    | ("u" | "update") :: _node :: edge :: _ when List.mem edge Names.all_edges -> Some edge
    | "q" :: "approve" :: rest when not (List.exists is_help_or_show rest) ->
        Some Names.edge_approve
    | "q" :: quest :: "approve" :: node :: rest
      when not (String.starts_with ~prefix:"-" quest)
           && not (is_quest_verb quest)
           && not (String.starts_with ~prefix:"-" node)
           && not (List.exists is_help_or_show rest) ->
        Some Names.edge_approve
    | _ :: rest -> go rest
    | [] -> None in
  if Util.contains_sub cmd "bp3" && (Util.contains_sub cmd " q " || Util.contains_sub cmd "\tq ") then go toks
  else None

let filter_window ~around ~window steps =
  let w = max 0 window in
  let lo = around - w and hi = around + w in
  List.filter (fun (qs : query_step) -> qs.qs_step >= lo && qs.qs_step <= hi) steps

(* Milliseconds matter: a grade's wall is the span of its lines. *)
let seconds ts =
  if String.length ts < 20 then None
  else
    match Util.epoch_of_iso (String.sub ts 0 19 ^ "Z") with
    | None -> None
    | Some s ->
        let frac = String.sub ts 19 (String.length ts - 19) in
        if frac = "Z" then Some s
        else if String.length frac >= 3 && frac.[0] = '.' && frac.[String.length frac - 1] = 'Z' then
          (match float_of_string_opt ("0" ^ String.sub frac 0 (String.length frac - 1)) with
           | Some f -> Some (s +. f)
           | None -> None)
        else None

(* Intervals [a, b) in epoch seconds: parallel tool calls overlap, so
   time is the union of the spans, never the sum of their lengths. *)
let merge spans =
  List.sort compare (List.filter (fun (a, b) -> b > a) spans)
  |> List.fold_left (fun acc (a, b) -> match acc with
      | (pa, pb) :: rest when a <= pb -> (pa, Float.max pb b) :: rest
      | _ -> (a, b) :: acc) []
  |> List.rev

let measure spans = List.fold_left (fun acc (a, b) -> acc +. (b -. a)) 0. (merge spans)

let inter xs ys =
  let ys = merge ys in
  List.concat_map (fun (a, b) ->
      List.filter_map (fun (c, d) ->
          let lo = Float.max a c and hi = Float.min b d in if hi > lo then Some (lo, hi) else None) ys)
    (merge xs)

let ms v = Float.round (v *. 1000.) /. 1000.

(* Active grading seconds: consecutive non-tool inter-event gaps strictly
   greater than gap_cap_s (default 120s) are dropped as idle/sleep/API stalls,
   while paired tool_spans clipped to [min_ts, max_ts] are unioned in full so
   legitimate long tool runs (e.g. >120s make check-full) are never truncated. *)
let default_grade_gap_cap_s = 120.

let active_seconds ?(gap_cap_s = default_grade_gap_cap_s) ~tool_spans stamps =
  match List.sort Float.compare stamps with
  | [] | [ _ ] -> 0.
  | lo :: _ as ts ->
      let rec last_of x = function [] -> x | y :: rest -> last_of y rest in
      let hi = last_of lo ts in
      let rec collect_gaps acc = function
        | a :: (b :: _ as rest) ->
            let acc = if b > a && b -. a <= gap_cap_s then (a, b) :: acc else acc in
            collect_gaps acc rest
        | _ -> acc in
      let clipped_tools =
        List.filter_map (fun (a, b) ->
            let c = Float.max lo a and d = Float.min hi b in
            if d > c then Some (c, d) else None) tool_spans in
      ms (measure (collect_gaps clipped_tools ts))

(* Each paired call's span; a call with no result counts nothing, so
   tool time is a lower bound. *)
let paired uses results =
  let at = Hashtbl.create 64 in
  List.iter (fun (id, r) -> if not (Hashtbl.mem at id) then Hashtbl.replace at id r) results;
  List.filter_map (fun (id, u) -> match Hashtbl.find_opt at id with Some r -> Some (u, r) | None -> None) uses

(* Total JSON field access: unexpected shapes read as absent, never
   raising to kill a scrape. *)
let member k j = match j with `Assoc fs -> (match List.assoc_opt k fs with Some v -> v | None -> `Null) | _ -> `Null
let str k j = match member k j with `String s -> s | _ -> ""
let int_of k j = match member k j with `Int n -> Some n | _ -> None
let bool_of k j = match member k j with `Bool b -> b | _ -> false

(* No allocation per position: session files can be tens of MB. *)
let find_from s i sub =
  let n = String.length sub and m = String.length s in
  let rec at i k = k = n || (s.[i + k] = sub.[k] && at i (k + 1)) in
  let rec go i = if i + n > m then None else if at i 0 then Some i else go (i + 1) in
  if n = 0 then None else go i

let contains s sub = find_from s 0 sub <> None

(* Strip leading `cd [-L|-P] <dir> (&& | ;)` wrappers iteratively while a
   non-empty command follows, so long worktree paths do not eat the 80-char
   cmd_head budget (Ticket #80). Preserves bare `cd <dir>`. *)
let strip_leading_cd s =
  let is_ws c = c = ' ' || c = '\t' || c = '\n' || c = '\r' in
  let skip_ws str i =
    let n = String.length str in
    let rec go k = if k < n && is_ws str.[k] then go (k + 1) else k in
    go i in
  let skip_token str i =
    let n = String.length str in
    let rec go k =
      if k >= n then k
      else match str.[k] with
        | '\'' ->
            let rec sq j = if j >= n then n else if str.[j] = '\'' then j + 1 else sq (j + 1) in
            go (sq (k + 1))
        | '"' ->
            let rec dq j =
              if j >= n then n
              else if str.[j] = '\\' && j + 1 < n then dq (j + 2)
              else if str.[j] = '"' then j + 1
              else dq (j + 1) in
            go (dq (k + 1))
        | '\\' when k + 1 < n -> go (k + 2)
        | c when is_ws c || c = ';' || c = '&' -> k
        | _ -> go (k + 1) in
    go i in
  let strip_once str =
    let n = String.length str in
    let i = skip_ws str 0 in
    if i + 2 >= n || str.[i] <> 'c' || str.[i + 1] <> 'd' || not (is_ws str.[i + 2]) then None
    else
      let rec skip_flags k =
        let k = skip_ws str k in
        if k + 2 < n && str.[k] = '-' && (str.[k + 1] = 'L' || str.[k + 1] = 'P' || str.[k + 1] = '-')
           && is_ws str.[k + 2] then
          skip_flags (k + 2)
        else k in
      let dir_start = skip_flags (i + 2) in
      let dir_end = skip_token str dir_start in
      if dir_end <= dir_start then None
      else
        let j = skip_ws str dir_end in
        let after_sep =
          if j + 1 < n && str.[j] = '&' && str.[j + 1] = '&' then Some (j + 2)
          else if j < n && str.[j] = ';' then Some (j + 1)
          else None in
        match after_sep with
        | None -> None
        | Some rest_start ->
            let rest = String.trim (String.sub str rest_start (n - rest_start)) in
            if rest = "" then None else Some rest in
  let rec loop cur =
    match strip_once cur with
    | Some next -> loop next
    | None -> cur in
  loop (String.trim s)

(* Compact command head (first 80 printable chars) for Warden rules. *)
let cmd_head s =
  let s = strip_leading_cd s in
  let n = min (String.length s) 80 in
  let buf = Buffer.create n in
  for i = 0 to n - 1 do
    let c = s.[i] in
    Buffer.add_char buf (if c = '\n' || c = '\r' || c = '\t' then ' ' else c)
  done;
  Buffer.contents buf

(* The grade join's two rules, on any harness's transcript: the first
   prompt names the node and the commit's first 7 characters, and the
   transcript lies inside [handoff, grade + 1s). *)
let prompt_names_grade prompt ~node ~commit =
  String.length commit >= 7 && contains prompt node && contains prompt (String.sub commit 0 7)

let span_in_window ~first_ts ~last_ts ~handed_at ~graded_at =
  match seconds first_ts, seconds last_ts, seconds handed_at, seconds graded_at with
  | Some a, Some b, Some h, Some g -> a >= h && b < g +. 1.
  | _ -> false

let join_line_names prompt ~node ~commit =
  let first = match String.index_opt prompt '\n' with Some i -> String.sub prompt 0 i | None -> prompt in
  prompt_names_grade first ~node ~commit

(* Extract optional [<role>] marker from the first line of a specialist grader brief,
   e.g. "Grade <node> [craft] at <sha7> ..." -> Some "craft"; legacy untagged -> None. *)
let extract_grade_role prompt =
  let first = match String.index_opt prompt '\n' with Some i -> String.sub prompt 0 i | None -> prompt in
  List.find_map
    (fun r -> if contains first (" [" ^ r ^ "] at ") then Some r else None)
    [ "correctness"; "craft"; "red-chair" ]

(* w stands as its own word in s: no id character on either side. *)
let has_word s w =
  let id_char c = match c with 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' | '.' -> true | _ -> false in
  let n = String.length w and m = String.length s in
  let rec from i = match find_from s i w with
    | None -> false
    | Some j ->
        ((j = 0 || not (id_char s.[j - 1])) && (j + n = m || not (id_char s.[j + n]))) || from (j + 1) in
  n > 0 && from 0

(* Every value a result shows for a JSON key, each with whether it closed. *)
let shown t key =
  List.concat_map (fun o ->
      let rec from i = match find_from t i o with
        | None -> []
        | Some k ->
            let start = k + String.length o in
            let rec stop j = if j >= String.length t || t.[j] = '"' || t.[j] = '\n' then j else stop (j + 1) in
            let j = stop start in
            let v = String.sub t start (j - start) in
            if j < String.length t && t.[j] = '"' then (v, true) :: from (j + 1)
            else (v, false) :: from j in
      from 0)
    [ "\"" ^ key ^ "\":\""; "\"" ^ key ^ "\": \"" ]

(* The command casts this quest's node: `q <Q> n <N> e handoff` or
   `q <Q> u|update <N> handoff`, with literal or same-command shell vars. *)
let casts_node command ~quest ~node =
  let tok = "\\([^ \t;&|]+\\)" in
  let re = Str.regexp ("\\(^\\|[ \t;&|(]\\)q[ \t]+" ^ tok ^ "[ \t]+\\(n[ \t]+" ^ tok ^ "[ \t]+e\\|\\(u\\|update\\)[ \t]+"
                       ^ tok ^ "\\)[ \t]+handoff\\($\\|[ \t;&|)]\\)") in
  let names value tok =
    tok = value
    || (let strip = List.fold_left (fun s (p, q) ->
            if String.length s >= String.length p + String.length q && String.starts_with ~prefix:p s
               && String.ends_with ~suffix:q s
            then String.sub s (String.length p) (String.length s - String.length p - String.length q) else s) in
        let var = strip tok [ ("\"", "\""); ("$", ""); ("{", "}") ] in
        var <> tok && var <> "" && String.for_all (function 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' -> true | _ -> false) var
        && List.exists (fun v -> has_word command (var ^ "=" ^ v)) [ value; "\"" ^ value ^ "\""; "'" ^ value ^ "'" ]) in
  let group g = try Some (Str.matched_group g command) with Not_found | Invalid_argument _ -> None in
  let rec from i = match (try Some (Str.search_forward re command i) with Not_found -> None) with
    | None -> false
    | Some k ->
        let q = group 2 and n = (match group 4 with Some n -> Some n | None -> group 6) in
        (match q, n with Some q, Some n -> names quest q && names node n | _ -> false) || from (k + 1) in
  from 0

(* ---------- monotonic step-window bounds for mid-node steer attribution ---------- *)

let min_int_opt = function
  | [] -> None
  | x :: rest -> Some (List.fold_left min x rest)

let max_int_opt = function
  | [] -> None
  | x :: rest -> Some (List.fold_left max x rest)

(* Given each chronological window's optional starting step, return the optional
   starting step of the next non-empty window after it. *)
let next_min_steps (min_steps : int option list) : int option list =
  let rec go = function
    | [] -> []
    | s :: rest ->
        let tail = go rest in
        let next_lo =
          match tail with
          | [] -> None
          | (child_self, child_next) :: _ ->
              (match child_self with Some _ as x -> x | None -> child_next) in
        (s, next_lo) :: tail in
  List.map snd (go min_steps)

let step_in_bounds ~min_step ~handoff_step ~next_min_step step =
  (match min_step with Some lo -> step >= lo | None -> true)
  && (match handoff_step with Some hi -> step <= hi | None -> true)
  && (match next_min_step with Some nlo -> step < nlo | None -> true)

(* Pure predicate matching short bp3-ticket-filing interruptions so
   human_steer ignores unrelated ticket pings without suppressing real
   code-edit or steering directives (Ticket #59). *)
let ticket_ping_phrases = [
  "bp3 ticket"; "file a ticket"; "create a ticket"; "add a ticket";
  "open a ticket"; "log a ticket";
]

let ticket_ping_steer_verbs = [
  "change"; "fix"; "edit"; "refactor"; "stop"; "instead";
  "don't"; "dont"; "rewrite"; "revert"; "undo"; "modify";
  "replace"; "rename"; "abort";
]

let is_ticket_ping_text s =
  let norm = String.lowercase_ascii (collapse_ws s) in
  norm <> ""
  && String.length norm <= 300
  && List.exists (fun p -> contains norm p) ticket_ping_phrases
  && not (List.exists (fun v -> has_word norm v) ticket_ping_steer_verbs)

(* Classify exact bp3 cold grader / planning-pass subagent prompt headers so
   human-log, human_turns_count, and red-ink round guards exclude headless
   subagent transcripts without suppressing real human prompts (Tickets #79, #91). *)
let is_cold_subagent_prompt raw =
  let s = String.trim raw in
  let first_line =
    match String.index_opt s '\n' with
    | Some i -> String.sub s 0 i
    | None -> s in
  let is_grade =
    String.starts_with ~prefix:"Grade " first_line
    && contains first_line " at "
    && (contains first_line " (full SHA " || contains first_line " in quest ") in
  let is_pass =
    List.exists
      (fun prefix -> String.starts_with ~prefix first_line)
      [ "Pass quest/entry ["; "Pass quest/exit [";
        "Pass map/entry ["; "Pass map/exit [";
        "Pass red-ink/entry ["; "Pass red-ink/exit [" ] in
  is_grade || is_pass
