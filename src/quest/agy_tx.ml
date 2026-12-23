(* Antigravity CLI (agy) transcripts (fast-agy-induct agy.1): one JSONL
   file per conversation under
   ~/.gemini/antigravity-cli/brain/<conv-id>/.system_generated/logs/transcript.jsonl
   with an optional sibling transcript_full.jsonl for truncated lines.
   Pure: text in, Tx.cost + tool_events + author windows out. *)

type msg = {
  m_step : int;
  m_ts : string;
  m_model : string;
  m_usage : Tx.usage;
  m_has_tools : bool;
}

type call = {
  c_step : int;
  c_ts : string;
  c_name : string;
  c_cmd : string;
}

type tx = {
  conv_id : string;
  first_prompt : string;
  first_ts : string;
  last_ts : string;
  stamps : float list;
  msgs : msg list;
  calls : call list;
  results : (int * string * bool) list; (* step_index, content, is_error *)
  tool_spans : (float * float) list;
  tool_events : Tx.tool_event list;
  s_user_steps : (int * float) list;    (* (step_index, epoch_s) of USER_INPUT lines *)
  marks : (float * bool) list;          (* stamp, ends_turn *)
  bad_at : string list;
  skipped_lines : int;
  bad_usage : int;
}

let member = Tx.member
let str = Tx.str
let int_of = Tx.int_of

(* agy wraps some string args in an extra JSON string layer (e.g. "\"ls -la\""). *)
let unquote_arg s =
  let s = String.trim s in
  if String.length s >= 2 && s.[0] = '"' && s.[String.length s - 1] = '"' then
    (try match Yojson.Safe.from_string s with `String inner -> inner | _ -> s
     with Yojson.Json_error _ -> s)
  else s

let is_ask_question_tool = function
  | "ask_question" | "AskUserQuestion" -> true
  | _ -> false

let tool_result_text j =
  let c = str "content" j in
  if c <> "" then c
  else
    let o = str "output" j in
    if o <> "" then o else str "result" j

let usage_of j =
  match int_of "input_tokens" j, int_of "output_tokens" j, int_of "cache_read_tokens" j with
  | Some input, Some output, Some cache_read ->
      Some { Tx.input; output; cache_read; cache_write = 0 }
  | _ -> None

let has_truncated j =
  match member "truncated_fields" j with
  | `List (_ :: _) -> true
  | `Assoc (_ :: _) -> true
  | _ -> false

(* agy invoke_subagent sessions deliver their prompt in a SYSTEM_MESSAGE
   wrapper: "...[Message] ... content=<prompt>\n</SYSTEM_MESSAGE>".
   Strip the wrapper so Tx.join_line_names and Brief.is_verbatim match
   the prompt verbatim. *)
let unwrap_system_prompt s =
  let marker = " content=" in
  let body = match Tx.find_from s 0 marker with
    | Some i ->
        let start = i + String.length marker in
        String.sub s start (String.length s - start)
    | None -> s in
  let strip_suffix suf x =
    let n = String.length x and m = String.length suf in
    if n >= m && String.sub x (n - m) m = suf then String.sub x 0 (n - m) else x in
  body |> strip_suffix "\n</SYSTEM_MESSAGE>" |> strip_suffix "</SYSTEM_MESSAGE>"

(* agy wraps USER_INPUT in "<USER_REQUEST>\n...\n</USER_REQUEST>\n<ADDITIONAL_METADATA>...".
   Extract the inner request body and drop trailing metadata so /compact checks
   and human-log excerpts see the actual user text. *)
let unwrap_user_request s =
  let trimmed = String.trim s in
  let body =
    match Tx.find_from trimmed 0 "<USER_REQUEST>" with
    | Some i ->
        let start = i + String.length "<USER_REQUEST>" in
        let tail = String.sub trimmed start (String.length trimmed - start) in
        (match Tx.find_from tail 0 "</USER_REQUEST>" with
         | Some j -> String.sub tail 0 j
         | None -> tail)
    | None ->
        (match Tx.find_from trimmed 0 "<ADDITIONAL_METADATA>" with
         | Some i -> String.sub trimmed 0 i
         | None -> trimmed) in
  String.trim body

(* Parse an agy transcript.jsonl; when ~full_text is provided and a line
   carries truncated_fields, replace it with the matching line from
   transcript_full.jsonl (by index). *)
let parse ?(conv_id = "") ?full_text text =
  let lines = Array.of_list (String.split_on_char '\n' text) in
  let full_lines = lazy (
    match full_text with
    | None -> [||]
    | Some ft -> Array.of_list (String.split_on_char '\n' ft)) in
  let first_prompt = ref "" and first_ts = ref "" and last_ts = ref "" and stamps = ref [] in
  let msgs = ref [] and calls = ref [] and results = ref [] in
  let tool_spans = ref [] and tool_events = ref [] and user_steps = ref [] and marks = ref [] in
  let bad_at = ref [] and skipped = ref 0 and bad_usage = ref 0 in
  (* Monotonic server/runtime clock floor: a USER_INPUT at step S cannot have
     been delivered earlier than a non-user step < S (guards queued UI inputs
     and backwards wall-clock skew from leaking into earlier node windows). *)
  let max_clock = ref Float.neg_infinity in
  let bump_clock ts =
    match Tx.seconds ts with
    | Some at when at > !max_clock -> max_clock := at
    | _ -> () in
  (* pending tool batch from the most recent PLANNER_RESPONSE *)
  let turn_seq = ref 0 in
  let pending : (string * string * float * int * int) list ref = ref [] in
  Array.iteri (fun idx raw_line ->
      if String.trim raw_line <> "" then
        let parsed = try Some (Yojson.Safe.from_string raw_line) with Yojson.Json_error _ -> None in
        let parsed = match parsed with
          | Some (`Assoc _ as j) when has_truncated j ->
              let fl = Lazy.force full_lines in
              if idx < Array.length fl && String.trim fl.(idx) <> "" then
                (try Some (Yojson.Safe.from_string fl.(idx)) with Yojson.Json_error _ -> Some j)
              else Some j
          | other -> other in
        match parsed with
        | Some (`Assoc _ as j) ->
            let ts = str "created_at" j in
            let step = Option.value (int_of "step_index" j) ~default:idx in
            if ts <> "" then begin
              if !first_ts = "" then first_ts := ts;
              last_ts := ts;
              (match Tx.seconds ts with Some at -> stamps := at :: !stamps | None -> ())
            end;
            (match str "type" j with
             | "USER_INPUT" ->
                 let content = str "content" j in
                 if !first_prompt = "" then first_prompt := content;
                 let trimmed = unwrap_user_request content in
                 (match Tx.seconds ts with
                  | Some at
                    when trimmed <> ""
                         && not (String.starts_with ~prefix:"/compact" trimmed)
                         && not (Tx.is_ticket_ping_text trimmed) ->
                      let eff_at = Float.max at !max_clock in
                      user_steps := (step, eff_at) :: !user_steps
                  | _ -> ())
             | "SYSTEM_MESSAGE" ->
                 bump_clock ts;
                 if !first_prompt = "" then first_prompt := unwrap_system_prompt (str "content" j)
             | "PLANNER_RESPONSE" ->
                 bump_clock ts;
                 incr turn_seq;
                 let turn = !turn_seq in
                 let tcs = match member "tool_calls" j with `List xs -> xs | _ -> [] in
                 let has_tools = tcs <> [] in
                 (match Tx.seconds ts with
                  | Some at -> marks := (at, not has_tools) :: !marks
                  | None -> ());
                 (match usage_of j with
                  | Some u ->
                      msgs := { m_step = step; m_ts = ts; m_model = str "model" j;
                                m_usage = u; m_has_tools = has_tools } :: !msgs
                  | None ->
                      incr bad_usage;
                      bad_at := ts :: !bad_at);
                 pending := [];
                 List.iter (fun tc ->
                     let name = str "name" tc in
                     let args = member "args" tc in
                     let cmd = unquote_arg (str "CommandLine" args) in
                     calls := { c_step = step; c_ts = ts; c_name = name; c_cmd = cmd } :: !calls;
                     let start_s = Option.value (Tx.seconds ts) ~default:0. in
                     pending := !pending @ [ (name, cmd, start_s, step, turn) ]) tcs
             | "GENERIC" | "TOOL_RESULT" ->
                 bump_clock ts;
                 let status = str "status" j in
                 let is_err = status = "ERROR" in
                 let content = tool_result_text j in
                 let at = Tx.seconds ts in
                 (match at with Some a -> marks := (a, false) :: !marks | None -> ());
                 results := (step, content, is_err) :: !results;
                 (match !pending with
                  | (name, cmd, start_s, pstep, pturn) :: rest ->
                      pending := rest;
                      let end_s = Option.value at ~default:start_s in
                      if end_s > start_s then tool_spans := (start_s, end_s) :: !tool_spans;
                      let err_sig = if is_err then Tx.error_signature ~cmd ~result_text:content else "" in
                      tool_events := { Tx.te_name = name; te_cmd_head = Tx.cmd_head cmd;
                                       te_error = is_err; te_err_sig = err_sig;
                                       te_start = start_s; te_end = end_s;
                                       te_step = pstep; te_turn = pturn } :: !tool_events
                  | [] -> ())
             | _ -> ())
        | _ -> incr skipped)
    lines;
  { conv_id;
    first_prompt = !first_prompt; first_ts = !first_ts; last_ts = !last_ts; stamps = List.rev !stamps;
    msgs = List.rev !msgs; calls = List.rev !calls; results = List.rev !results;
    tool_spans = List.rev !tool_spans; tool_events = List.rev !tool_events;
    s_user_steps = List.rev !user_steps;
    marks = List.stable_sort (fun (a, _) (b, _) -> compare a b) (List.rev !marks);
    bad_at = List.rev !bad_at; skipped_lines = !skipped; bad_usage = !bad_usage }

let self_checks tx = tx.bad_usage = 0 && tx.msgs <> []

let cost tx =
  let sum f = List.fold_left (fun acc m -> acc + f m.m_usage) 0 tx.msgs in
  let last = match List.rev tx.msgs with m :: _ -> Some m | [] -> None in
  let wall, active = match Tx.seconds tx.first_ts, Tx.seconds tx.last_ts with
    | Some a, Some b ->
        (Float.round ((b -. a) *. 1000.) /. 1000.,
         if b > a then Tx.active_seconds ~tool_spans:tx.tool_spans tx.stamps else 0.)
    | _ -> (0., 0.) in
  let tool_errors = List.length (List.filter (fun (e : Tx.tool_event) -> e.te_error) tx.tool_events) in
  { Tx.wall_s = wall;
    active_s = active;
    tool_calls = List.length tx.calls;
    context_end = (match last with
        | Some m -> m.m_usage.input + m.m_usage.cache_read + m.m_usage.cache_write + m.m_usage.output
        | None -> 0);
    tokens_in = sum (fun u -> u.input);
    tokens_out = sum (fun u -> u.output);
    tokens_cache_read = sum (fun u -> u.cache_read);
    tokens_cache_write = sum (fun u -> u.cache_write);
    model = (match last with
        | Some m -> if Metrics.model_ok m.m_model then m.m_model else "other"
        | None -> "unknown");
    tool_s = Tx.ms (Tx.measure tx.tool_spans);
    tool_errors;
    turns = List.length tx.msgs }

(* ---------- author windows ---------- *)

let casts_handoff tx ~quest ~node ~commit ~from ~upto =
  let in_window ts = match Tx.seconds ts with Some t -> t >= from && t < upto +. 1. | None -> false in
  String.length commit >= 7
  && List.exists (fun (c : call) ->
         c.c_name = "run_command" && in_window c.c_ts
         && Tx.casts_node c.c_cmd ~quest ~node
         && (Tx.contains c.c_cmd (String.sub commit 0 7)
             || List.exists (fun (st, txt, is_err) ->
                    st > c.c_step && not is_err
                    && (Tx.contains txt commit || Tx.contains txt "\"state\":\"handed_off\""))
                  tx.results))
       tx.calls

type window_spend = {
  w_key : string;
  w_msgs : msg list;
  w_tools : int;
  w_errors : int;
  w_bad : int;
  w_events : Tx.tool_event list;
  w_user_steps : (int * float) list;
}

let assign tx windows =
  let taken = Hashtbl.create 256 in
  let inside (_, from, upto) ts = match Tx.seconds ts with Some t -> t >= from && t < upto +. 1. | None -> false in
  let inside_f (_, from, upto) t = t >= from && t < upto +. 1. in
  let take k = not (Hashtbl.mem taken k) && (Hashtbl.replace taken k (); true) in
  let non_kickoff = match tx.s_user_steps with [] -> [] | _ :: rest -> rest in
  let first_pass =
    List.map (fun ((key, _, _) as w) ->
        let msgs = List.filter (fun (m : msg) -> inside w m.m_ts && take ("m" ^ string_of_int m.m_step)) tx.msgs in
        let calls = List.filteri (fun i (c : call) -> inside w c.c_ts && take ("c" ^ string_of_int i)) tx.calls in
        let events = List.filteri (fun i (e : Tx.tool_event) -> inside_f w e.te_start && take ("e" ^ string_of_int i)) tx.tool_events in
        let errors = List.length (List.filter (fun (e : Tx.tool_event) -> e.te_error) events) in
        let bad = List.filteri (fun i ts -> inside w ts && take ("b" ^ string_of_int i)) tx.bad_at in
        let min_step =
          Tx.min_int_opt
            (List.map (fun (m : msg) -> m.m_step) msgs
             @ List.map (fun (c : call) -> c.c_step) calls
             @ List.map (fun (e : Tx.tool_event) -> e.te_step) events) in
        let handoff_step =
          Tx.max_int_opt
            (List.filter_map (fun (c : call) ->
                 if c.c_name = "run_command" && Tx.extract_edge_tag c.c_cmd = Some "handoff" then
                   Some c.c_step
                 else None) calls) in
        (w, key, msgs, calls, events, errors, bad, min_step, handoff_step))
      windows in
  let next_los =
    Tx.next_min_steps (List.map (fun (_, _, _, _, _, _, _, min_step, _) -> min_step) first_pass) in
  List.map2 (fun (w, key, msgs, calls, events, errors, bad, min_step, handoff_step) next_min_step ->
      let usteps =
        List.filteri (fun i (step, at) ->
            inside_f w at
            && Tx.step_in_bounds ~min_step ~handoff_step ~next_min_step step
            && take ("u" ^ string_of_int i))
          non_kickoff in
      { w_key = key; w_msgs = msgs; w_tools = List.length calls; w_errors = errors;
        w_bad = List.length bad; w_events = events; w_user_steps = usteps })
    first_pass next_los

let author_cost msgs tool_calls tool_errors =
  let sum f = List.fold_left (fun acc m -> acc + f m.m_usage) 0 msgs in
  let last = match List.rev msgs with m :: _ -> Some m | [] -> None in
  { Tx.wall_s = 0.; active_s = 0.; tool_calls;
    context_end = (match last with
        | Some m -> m.m_usage.input + m.m_usage.cache_read + m.m_usage.cache_write + m.m_usage.output
        | None -> 0);
    tokens_in = sum (fun u -> u.input);
    tokens_out = sum (fun u -> u.output);
    tokens_cache_read = sum (fun u -> u.cache_read);
    tokens_cache_write = sum (fun u -> u.cache_write);
    model = (match last with
        | Some m -> if Metrics.model_ok m.m_model then m.m_model else "other"
        | None -> "unknown");
    tool_s = 0.; tool_errors; turns = List.length msgs }

type window_times = { t_wall : float; t_active : float; t_tool : float }

let window_times tx ~from ~upto =
  let inside t = t >= from && t < upto +. 1. in
  let marks = List.filter (fun (t, _) -> inside t) tx.marks in
  let rec gaps = function
    | (a, ended) :: ((b, _) :: _ as rest) -> if ended then gaps rest else (a, b) :: gaps rest
    | _ -> [] in
  let present = Tx.inter (gaps marks) [ (from, upto) ] in
  let spans = List.filter (fun (a, _) -> inside a) tx.tool_spans in
  { t_wall = Float.max 0. (upto -. from);
    t_active = Tx.ms (Tx.measure present);
    t_tool = Tx.ms (Tx.measure (Tx.inter spans present)) }

(* ---------- full-session human interactions & step query (warden-planned-gates session.1) ---------- *)

let ask_question_summary args =
  let raw_qs = member "questions" args in
  let qs_json = match raw_qs with
    | `List _ as l -> Some l
    | `String s ->
        let u = unquote_arg s in
        (try Some (Yojson.Safe.from_string u) with Yojson.Json_error _ -> None)
    | _ -> None in
  match qs_json with
  | Some (`List items) ->
      items
      |> List.filter_map (fun it ->
             let q = String.trim (str "question" it) in
             if q <> "" then Some q else None)
      |> String.concat " | "
  | _ -> ""

let planner_text j =
  let direct =
    List.find_opt (fun s -> String.trim s <> "")
      [ str "content" j; str "response" j; str "text" j; str "output" j ] in
  match direct with
  | Some s -> s
  | None ->
      let tcs = match member "tool_calls" j with `List xs -> xs | _ -> [] in
      let names = List.filter_map (fun tc ->
          let nm = str "name" tc in
          if nm = "" then None else Some nm) tcs in
      if names <> [] then "tool_calls: " ^ String.concat ", " names
      else str "thinking" j

let resolve_agy_lines ?full_text text =
  let lines = Array.of_list (String.split_on_char '\n' text) in
  let full_lines = lazy (
    match full_text with
    | None -> [||]
    | Some ft -> Array.of_list (String.split_on_char '\n' ft)) in
  Array.mapi (fun idx raw_line ->
      if String.trim raw_line = "" then None
      else
        let parsed = try Some (Yojson.Safe.from_string raw_line) with Yojson.Json_error _ -> None in
        match parsed with
        | Some (`Assoc _ as j) when has_truncated j ->
            let fl = Lazy.force full_lines in
            if idx < Array.length fl && String.trim fl.(idx) <> "" then
              (try Some (idx, Yojson.Safe.from_string fl.(idx)) with Yojson.Json_error _ -> Some (idx, j))
            else Some (idx, j)
        | Some (`Assoc _ as j) -> Some (idx, j)
        | _ -> None) lines

let parse_interactions ?full_text text =
  let resolved = resolve_agy_lines ?full_text text in
  let turns = ref [] in
  let last_agent = ref "" in
  let recent_edges = ref [] in
  let pending : (string * string) list ref = ref [] in
  let add_edge e =
    if not (List.mem e !recent_edges) then recent_edges := !recent_edges @ [ e ] in
  Array.iter (function
      | None -> ()
      | Some (idx, j) ->
          let ts = str "created_at" j in
          let step = Option.value (int_of "step_index" j) ~default:idx in
          (match str "type" j with
           | "USER_INPUT" ->
               let content = unwrap_user_request (str "content" j) in
               if content <> "" && not (String.starts_with ~prefix:"/compact" content) then begin
                 let at = Option.value (Tx.seconds ts) ~default:0. in
                 turns := {
                   Tx.ht_step = step; ht_ts = at; ht_iso = ts;
                   ht_source = "user_input";
                   ht_agent_asked = Tx.clip ~max_chars:300 !last_agent;
                   ht_human_said = Tx.clip ~max_chars:1000 content;
                   ht_nearby_edges = !recent_edges;
                 } :: !turns;
                 recent_edges := []
               end
           | "PLANNER_RESPONSE" ->
               let txt = planner_text j in
               if String.trim txt <> "" then last_agent := txt;
               let tcs = match member "tool_calls" j with `List xs -> xs | _ -> [] in
               pending := [];
               List.iter (fun tc ->
                   let name = str "name" tc in
                   let args = member "args" tc in
                   let cmd = unquote_arg (str "CommandLine" args) in
                   (match Tx.extract_edge_tag cmd with Some e -> add_edge e | None -> ());
                   let qs = if is_ask_question_tool name then ask_question_summary args else "" in
                   pending := !pending @ [ (name, qs) ]) tcs
           | "GENERIC" | "TOOL_RESULT" ->
               let (tool_name, qs) =
                 match !pending with
                 | (name, q) :: rest -> pending := rest; (name, q)
                 | [] ->
                     let nm =
                       let a = str "tool_name" j in
                       if a <> "" then a else str "name" j in
                     (nm, "") in
               if is_ask_question_tool tool_name then begin
                 let body = Tx.strip_agy_tool_headers (tool_result_text j) in
                 if body <> "" then begin
                   let at = Option.value (Tx.seconds ts) ~default:0. in
                   let asked = if qs <> "" then qs else !last_agent in
                   turns := {
                     Tx.ht_step = step; ht_ts = at; ht_iso = ts;
                     ht_source = "ask_question";
                     ht_agent_asked = Tx.clip ~max_chars:300 asked;
                     ht_human_said = Tx.clip ~max_chars:1000 body;
                     ht_nearby_edges = !recent_edges;
                   } :: !turns;
                   recent_edges := []
                 end
               end
           | _ -> ())) resolved;
  List.rev !turns

let query_window ?full_text ~around ~window text =
  let resolved = resolve_agy_lines ?full_text text in
  let steps = ref [] in
  Array.iter (function
      | None -> ()
      | Some (idx, j) ->
          let ts = str "created_at" j in
          let step = Option.value (int_of "step_index" j) ~default:idx in
          let (role, raw_text) = match str "type" j with
            | "USER_INPUT" -> ("user", unwrap_user_request (str "content" j))
            | "SYSTEM_MESSAGE" -> ("system", unwrap_system_prompt (str "content" j))
            | "PLANNER_RESPONSE" ->
                let tcs = match member "tool_calls" j with `List xs -> xs | _ -> [] in
                let txt = planner_text j in
                let role =
                  if tcs <> [] && str "content" j = "" && str "response" j = ""
                     && str "text" j = "" && str "output" j = ""
                  then "tool_call" else "assistant" in
                (role, txt)
            | "GENERIC" | "TOOL_RESULT" -> ("tool_result", tool_result_text j)
            | other -> ("system", other ^ ": " ^ str "content" j) in
          steps := { Tx.qs_step = step; qs_ts = ts; qs_role = role;
                     qs_text = Tx.clip ~max_chars:2000 raw_text } :: !steps) resolved;
  Tx.filter_window ~around ~window (List.rev !steps)
