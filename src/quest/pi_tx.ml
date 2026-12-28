(* pi sessions (pi-metrics reader.1): one JSONL file per session, a
   `session` header then entries in a tree (id/parentId). Read into the
   shared Tx.cost record so a pi grade is measured like any other
   harness. Pure: text in, facts out. *)

(* One usage-bearing entry: an assistant message, a `usage` entry, a
   compaction or branch summary, or a tool result with nested model work.
   All of them count toward pi's own session totals. *)
type entry = {
  e_id : string;
  e_ts : string;
  e_step : int;
  e_model : string;
  e_usage : Tx.usage;
  e_assistant : bool;
}

type shell_call = {
  sc_start : float;
  sc_end : float option;
  sc_step : int;
  sc_id : string;
  sc_tool : string;
  sc_cmd : string;
  sc_helper_output : string option;
}

type tx = {
  session : string;        (* the header's id; "" when the file has no header *)
  cwd : string;
  first_prompt : string;   (* the first user message's text: matched against, never stored *)
  first_ts : string;
  last_ts : string;
  stamps : float list;     (* epoch seconds of non-session entries from first user message onward *)
  entries : entry list;    (* file order *)
  tool_calls : (string * int) list;    (* (toolCallId, 1-based line step), first-seen order *)
  tool_results : string list;  (* toolResult toolCallIds *)
  tool_spans : (float * float) list;   (* [toolCall entry, toolResult entry) per paired call (measure.1) *)
  tool_events : Tx.tool_event list;
  s_user_steps : (int * float) list;   (* (line_1based, epoch_s) of role=user messages *)
  shell_calls : shell_call list;       (* bash / codemode calls paired with toolResult sc_end *)
  tool_result_texts : (string * string * bool) list;   (* (toolCallId, text, is_err) *)
  tool_errors : int;
  has_assistant_text : bool;
  has_verdict_line : bool;
  last_stop_reason : string;
  last_error_message : string;
  last_assistant_step : int option;
  skipped_lines : int;     (* not JSON, or JSON that is not an object *)
  bad_usage : int;         (* usage lacking a count, or whose totalTokens is not their sum *)
  bad_usages : (int * float option) list;   (* (1-based line step, epoch seconds) of rejected usage entries *)
}

let member = Tx.member
let str = Tx.str
let int_of = Tx.int_of

(* All four counts and the total, and the total adds up: `reasoning` is
   already in output and cacheWrite1h inside cacheWrite, so neither is
   added (message-types.md). *)
let usage_of j =
  match int_of "input" j, int_of "output" j, int_of "cacheRead" j, int_of "cacheWrite" j, int_of "totalTokens" j with
  | Some input, Some output, Some cache_read, Some cache_write, Some total
    when input + output + cache_read + cache_write = total ->
      Some { Tx.input; output; cache_read; cache_write }
  | _ -> None

let text_of content =
  match content with
  | `String s -> s
  | `List blocks -> String.concat "\n" (List.filter_map (fun b ->
      if str "type" b = "text" then (match member "text" b with `String s -> Some s | _ -> None) else None) blocks)
  | _ -> ""

let shell_payload ~name args =
  if name = "bash" then str "command" args
  else if name = "codemode" then str "code" args
  else ""

let cmd_head_for ~name cmd =
  if name = "codemode" then
    let trimmed = String.trim cmd in
    if trimmed = "" then ""
    else "codemode:" ^ String.sub (Digest.to_hex (Digest.string trimmed)) 0 8
  else Tx.cmd_head cmd

(* Only the entire output of a stored-helper invocation can be a dispatch
   receipt. Never search through logs, diffs, or the helper's JS source. *)
let stored_helper = Str.regexp {|^\(return +\)?await +eval(load(['"][a-zA-Z0-9_-]+['"]))(|}

let helper_output cmd text =
  if not (Str.string_match stored_helper (String.trim cmd) 0)
     || Tx.extract_edge_tag cmd <> None then None
  else
    match String.split_on_char '\n' (String.trim text) |> List.filter (fun l -> l <> "") with
    | [line]
    | ["Script completed"; _; "Output:"; line] when String.starts_with ~prefix:"[" line ->
        Some line
    | _ -> None

let text_has_verdict_line s =
  String.split_on_char '\n' s
  |> List.exists (fun raw ->
         let t = String.lowercase_ascii (String.trim raw) in
         String.starts_with ~prefix:"verdict:" t)

let parse text =
  let session = ref "" and cwd = ref "" and first_prompt = ref "" and first_ts = ref "" and last_ts = ref "" in
  let stamps = ref [] in
  let entries = ref [] and calls = ref [] and results = ref [] and skipped = ref 0 and bad = ref 0 in
  let bad_usages = ref [] and raw_shell_calls = ref [] and result_texts = ref [] in
  let helper_outputs = Hashtbl.create 8 in
  let seen_call = Hashtbl.create 64 and call_meta = Hashtbl.create 64 and result_end_at = Hashtbl.create 64 in
  let turn_seq = ref 0 in
  let uses = ref [] and results_at = ref [] and events = ref [] and user_steps = ref [] and tool_errors = ref 0 in
  let has_assistant_text = ref false and has_verdict_line = ref false in
  let last_stop_reason = ref "" and last_error_message = ref "" and last_assistant_step = ref None in
  let add_usage ~step ~assistant ~model j u_json =
    match usage_of u_json with
    | Some u -> entries := { e_id = str "id" j; e_ts = str "timestamp" j; e_step = step;
                             e_model = model; e_usage = u; e_assistant = assistant } :: !entries
    | None ->
        incr bad;
        bad_usages := (step, Tx.seconds (str "timestamp" j)) :: !bad_usages in
  List.iteri (fun line_idx line ->
      if String.trim line <> "" then
        match (try Some (Yojson.Safe.from_string line) with Yojson.Json_error _ -> None) with
        | Some (`Assoc _ as j) ->
            let ts = str "timestamp" j in
            let step = line_idx + 1 in
            if ts <> "" && str "type" j <> "session" then last_ts := ts;
            (match str "type" j with
             | "session" -> session := str "id" j; cwd := str "cwd" j
             | "message" ->
                 let m = member "message" j in
                 (match str "role" m with
                  | "user" ->
                      let txt = text_of (member "content" m) in
                      if !first_ts = "" then begin first_prompt := txt; first_ts := ts end;
                      (match Tx.seconds ts with
                       | Some at
                         when String.trim txt <> ""
                              && not (Tx.is_ticket_ping_text txt) ->
                           user_steps := (step, at) :: !user_steps
                       | _ -> ())
                  | "assistant" ->
                      incr turn_seq;
                      let turn = !turn_seq in
                      let atxt = text_of (member "content" m) in
                      if String.trim atxt <> "" then
                        has_assistant_text := true;
                      if text_has_verdict_line atxt then
                        has_verdict_line := true;
                      last_stop_reason := String.lowercase_ascii (String.trim (str "stopReason" m));
                      last_error_message := String.trim (str "errorMessage" m);
                      last_assistant_step := Some step;
                      (* an assistant message always carries usage: none is a bad read *)
                      add_usage ~step ~assistant:true ~model:(str "model" m) j (member "usage" m);
                      (match member "content" m with
                       | `List blocks -> List.iter (fun b ->
                           if str "type" b = "toolCall" then
                             let id = str "id" b in
                             if Hashtbl.mem seen_call id then Hashtbl.replace helper_outputs id None
                             else if id <> "" then begin
                               Hashtbl.replace seen_call id (); calls := (id, step) :: !calls;
                               let name = str "name" b in
                               let cmd = shell_payload ~name (member "arguments" b) in
                               let start_s = Option.value (Tx.seconds ts) ~default:0. in
                               Hashtbl.replace call_meta id (name, cmd, start_s, step, turn);
                               if (name = "bash" || name = "codemode") && cmd <> "" then
                                 raw_shell_calls := (start_s, step, id, name, cmd) :: !raw_shell_calls;
                               (match Tx.seconds ts with Some at -> uses := (id, at) :: !uses | None -> ()) end) blocks
                       | _ -> ())
                  | "toolResult" ->
                      let cid = str "toolCallId" m in
                      let is_err = Tx.bool_of "isError" m in
                      if is_err then incr tool_errors;
                      results := cid :: !results;
                      let rtxt = text_of (member "content" m) in
                      if cid <> "" && rtxt <> "" then
                        result_texts := (cid, rtxt, is_err) :: !result_texts;
                      let end_at = Tx.seconds ts in
                      (match end_at with
                       | Some at ->
                           results_at := (cid, at) :: !results_at;
                           if cid <> "" && not (Hashtbl.mem result_end_at cid) then
                             Hashtbl.replace result_end_at cid at
                       | None -> ());
                      (match Hashtbl.find_opt call_meta cid with
                       | Some (name, cmd, start_s, c_step, turn) ->
                           if name = "codemode" then begin
                             let output =
                               if not (Hashtbl.mem helper_outputs cid)
                                  && str "toolName" m = name && member "isError" m = `Bool false
                               then helper_output cmd rtxt else None in
                             Hashtbl.replace helper_outputs cid output
                           end;
                           let err_sig = if is_err then Tx.error_signature ~cmd ~result_text:rtxt else "" in
                           events := { Tx.te_name = name; te_cmd_head = cmd_head_for ~name cmd;
                                       te_error = is_err; te_err_sig = err_sig; te_start = start_s;
                                       te_end = Option.value end_at ~default:start_s;
                                       te_step = c_step; te_turn = turn } :: !events
                       | None -> Hashtbl.replace helper_outputs cid None);
                      if member "usage" m <> `Null then add_usage ~step ~assistant:false ~model:"" j (member "usage" m)
                  | _ -> ())
             | _ ->
                 (* usage, compaction, branch_summary: usage when present *)
                 if member "usage" j <> `Null then add_usage ~step ~assistant:false ~model:(str "model" j) j (member "usage" j));
            if ts <> "" && str "type" j <> "session" && !first_ts <> "" then
              (match Tx.seconds ts with Some at -> stamps := at :: !stamps | None -> ())
        | _ -> incr skipped)
    (String.split_on_char '\n' text);
  let shell_calls =
    List.rev !raw_shell_calls
    |> List.map (fun (sc_start, sc_step, sc_id, sc_tool, sc_cmd) ->
           { sc_start; sc_end = Hashtbl.find_opt result_end_at sc_id;
             sc_step; sc_id; sc_tool; sc_cmd;
             sc_helper_output = Option.join (Hashtbl.find_opt helper_outputs sc_id) }) in
  { session = !session; cwd = !cwd; first_prompt = !first_prompt; first_ts = !first_ts; last_ts = !last_ts;
    stamps = List.rev !stamps;
    entries = List.rev !entries; tool_calls = List.rev !calls; tool_results = List.rev !results;
    tool_spans = Tx.paired (List.rev !uses) (List.rev !results_at);
    tool_events = List.rev !events; s_user_steps = List.rev !user_steps;
    shell_calls; tool_result_texts = List.rev !result_texts;
    tool_errors = !tool_errors;
    has_assistant_text = !has_assistant_text;
    has_verdict_line = !has_verdict_line;
    last_stop_reason = !last_stop_reason;
    last_error_message = !last_error_message;
    last_assistant_step = !last_assistant_step;
    skipped_lines = !skipped; bad_usage = !bad; bad_usages = List.rev !bad_usages }

(* The read agrees with itself: every usage line added up, and every
   tool call has its result. Returns exact violated invariant (plus 1-based
   transcript step and missing tool_call_id) on failure; wall time has no
   check (quest.json, Tickets #109, #152). *)
type integrity_error =
  | Bad_usage of { step : int }
  | Missing_tool_result of { tool_call_id : string; step : int }

let integrity_detail tx =
  match tx.bad_usages with
  | (step, _) :: _ -> Error (Bad_usage { step })
  | [] ->
      if tx.bad_usage > 0 then Error (Bad_usage { step = 0 })
      else
        match List.find_opt (fun (cid, _) -> not (List.mem cid tx.tool_results)) tx.tool_calls with
        | Some (tool_call_id, step) -> Error (Missing_tool_result { tool_call_id; step })
        | None -> Ok ()

let check_integrity tx =
  match integrity_detail tx with
  | Ok () -> Ok ()
  | Error (Bad_usage _) -> Error "bad_usage"
  | Error (Missing_tool_result _) -> Error "missing_tool_result"

let self_checks tx = Result.is_ok (check_integrity tx)

let has_verdict_output tx = tx.has_assistant_text

(* Transport failure without a verdict (Ticket #163): explicit Pi error/abort
   stopReason or errorMessage without a VERDICT: line, or a mid-tool disconnect
   leaving an unpaired toolCall without a VERDICT: line. Corrupt usage without
   transport failure is never treated as a transport drop. *)
let transport_failure_detail tx =
  if tx.has_verdict_line then None
  else if tx.last_stop_reason = "error" || tx.last_stop_reason = "aborted" || tx.last_error_message <> "" then
    Some ("transport_error", tx.last_assistant_step, None)
  else
    match integrity_detail tx with
    | Error (Missing_tool_result { tool_call_id; step }) ->
        let step_opt = if step > 0 then Some step else None in
        Some ("missing_tool_result", step_opt, Some tool_call_id)
    | Ok () | Error (Bad_usage _) -> None

(* Tx.cost's meaning, field by field: wall is the span from the
   first user message to the last entry; context_end and model come from
   the last assistant message. *)
let cost tx =
  let sum f = List.fold_left (fun acc e -> acc + f e.e_usage) 0 tx.entries in
  let last = List.find_opt (fun e -> e.e_assistant) (List.rev tx.entries) in
  let turns = List.length (List.filter (fun e -> e.e_assistant) tx.entries) in
  let wall, active = match Tx.seconds tx.first_ts, Tx.seconds tx.last_ts with
    | Some a, Some b ->
        (Float.round ((b -. a) *. 1000.) /. 1000.,
         if b > a then Tx.active_seconds ~tool_spans:tx.tool_spans tx.stamps else 0.)
    | _ -> (0., 0.) in
  { Tx.wall_s = wall;
    active_s = active;
    tool_calls = List.length tx.tool_calls;
    context_end = (match last with
        | Some e -> e.e_usage.input + e.e_usage.cache_read + e.e_usage.cache_write + e.e_usage.output
        | None -> 0);
    tokens_in = sum (fun u -> u.input); tokens_out = sum (fun u -> u.output);
    tokens_cache_read = sum (fun u -> u.cache_read); tokens_cache_write = sum (fun u -> u.cache_write);
    model = (match last with
        | Some e -> if Metrics.model_ok e.e_model then e.e_model else "other"
        | None -> "unknown");
    tool_s = Tx.ms (Tx.measure tx.tool_spans);
    tool_errors = tx.tool_errors;
    turns }

(* ---------- author windows (pi-author-metrics-and-hooks pi-tx.1) ---------- *)

let wrapper_fields = [ "stdout"; "output"; "result"; "text"; "data" ]

let non_diff_json_candidate line =
  let t = String.trim line in
  if t = "" || t.[0] = '+' || t.[0] = '-' then None
  else if t.[0] = '{' then Some t
  else
    let lower = String.lowercase_ascii t in
    let prefixes = [ "stdout:"; "output:"; "result:" ] in
    match List.find_opt (fun p -> String.starts_with ~prefix:p lower) prefixes with
    | Some p ->
        let plen = String.length p in
        let rest = String.trim (String.sub t plen (String.length t - plen)) in
        if rest <> "" && rest.[0] = '{' then Some rest else None
    | None -> None

let rec expand_json_objects ~depth j =
  match j with
  | `Assoc fs ->
      let nested =
        if depth >= 2 then []
        else
          List.concat_map (fun (k, v) ->
              if List.mem k wrapper_fields then
                match v with
                | `String s -> extract_json_objects ~depth:(depth + 1) s
                | `Assoc _ as sub -> expand_json_objects ~depth:(depth + 1) sub
                | `List xs ->
                    List.concat_map (fun x ->
                        match x with
                        | `String s -> extract_json_objects ~depth:(depth + 1) s
                        | `Assoc _ as sub -> expand_json_objects ~depth:(depth + 1) sub
                        | _ -> []) xs
                | _ -> []
              else []) fs in
      j :: nested
  | `List xs when depth < 2 ->
      List.concat_map (fun x ->
          match x with
          | `Assoc _ as sub -> expand_json_objects ~depth:(depth + 1) sub
          | `String s -> extract_json_objects ~depth:(depth + 1) s
          | _ -> []) xs
  | `String s when depth < 2 ->
      extract_json_objects ~depth:(depth + 1) s
  | _ -> []

and extract_json_objects ~depth rtxt =
  let trimmed = String.trim rtxt in
  if trimmed = "" then []
  else
    let top_objs =
      match Yojson.Safe.from_string trimmed with
      | (`Assoc _ | `List _ | `String _) as j -> [ j ]
      | _ -> []
      | exception Yojson.Json_error _ ->
          String.split_on_char '\n' rtxt
          |> List.filter_map (fun line ->
                 match non_diff_json_candidate line with
                 | Some cand -> (
                     match Yojson.Safe.from_string cand with
                     | `Assoc _ as j -> Some j
                     | _ -> None
                     | exception Yojson.Json_error _ -> None)
                 | None -> None) in
    List.concat_map (expand_json_objects ~depth) top_objs

let json_objects_of_text rtxt = extract_json_objects ~depth:0 rtxt

let has_key k = function
  | `Assoc fs -> List.mem_assoc k fs
  | _ -> false

let handoff_receipt_of_json j =
  if not (Tx.bool_of "ok" j) then None
  else if has_key "revisions" j || has_key "grades" j
          || has_key "released" j || has_key "quest_fin" j then None
  else
    let q = String.trim (str "quest" j) in
    let n = String.trim (str "node" j) in
    let c = String.trim (str "commit" j) in
    if q = "" || n = "" || c = "" then None
    else
      let st = str "state" j in
      let fin = str "fin" j in
      let kind = str "kind" j in
      if st = "handed_off"
         || (st = "landed" && fin = "node_fin"
             && List.mem kind [ "direct"; "research"; "explore" ])
      then Some (q, n, c)
      else None

let result_proves_handoff ~quest ~node ~commit rtxt =
  String.length commit >= 7
  && List.exists
       (fun j ->
          match handoff_receipt_of_json j with
          | Some (q, n, c) ->
              q = quest && n = node
              && (c = commit
                  || (String.length c >= 7
                      && (String.starts_with ~prefix:c commit
                          || String.starts_with ~prefix:commit c)))
          | None -> false)
       (json_objects_of_text rtxt)

let result_is_handoff_receipt rtxt =
  List.exists (fun j -> Option.is_some (handoff_receipt_of_json j)) (json_objects_of_text rtxt)

let result_matches_commit ~quest ~node ~commit rtxt =
  let short = String.sub commit 0 7 in
  match json_objects_of_text rtxt with
  | _ :: _ as objs ->
      List.exists (fun j ->
          let q_ok = match str "quest" j with "" -> true | q -> q = quest in
          let n_ok = match str "node" j with "" -> true | n -> n = node in
          let c_str = str "commit" j in
          let c_ok = c_str <> "" && (c_str = commit || String.starts_with ~prefix:short c_str) in
          q_ok && n_ok && c_ok) objs
  | [] -> Tx.contains rtxt commit || Tx.contains rtxt short

let edge_allows_handoff_receipt ~tool cmd =
  match Tx.extract_edge_tag cmd with
  | None | Some "handoff" -> true
  | Some _ ->
      tool = "codemode"
      && Tx.contains (String.lowercase_ascii cmd) "handoff"

let sc_overlaps ~from ~upto sc =
  let hi = Float.max sc.sc_start (Option.value sc.sc_end ~default:sc.sc_start) in
  sc.sc_start < upto +. 1. && hi >= from

let overlaps ~from ~upto tx =
  List.exists (fun t -> t >= from && t < upto +. 1.) tx.stamps
  || List.exists (fun (a, b) -> a < upto +. 1. && Float.max a b >= from) tx.tool_spans
  || List.exists (sc_overlaps ~from ~upto) tx.shell_calls

let positive_suffix prefix s =
  match Util.strip_prefix ~prefix s with
  | Some digits when digits <> "" && digits.[0] <> '0' ->
      String.for_all (function '0' .. '9' -> true | _ -> false) digits
  | _ -> false

(* The tuple has no quest. Bind its successful start job to the actual
   Pi child sessions, not just a plausible-looking grade run name. *)
let helper_proves_handoff ~children ~quest ~node ~cycle ~commit ~upto output =
  let matches_child run = function
    | `String id when id <> "" ->
        (match List.filter (fun tx -> tx.session = id) children with
         | [tx] ->
             String.ends_with ~suffix:(Layout.run_desk_dir "/" quest node run) tx.cwd
             && (let first = List.hd (String.split_on_char '\n' tx.first_prompt) in
                 String.starts_with ~prefix:("Grade " ^ node ^ " ") first && Tx.has_word first commit)
             && (match Tx.seconds tx.first_ts with Some t -> t >= upto | None -> false)
         | _ -> false)
    | _ -> false in
  try
    match Yojson.Safe.from_string output with
    | `List [`String n; `String sha; `String run; `String job]
      when n = node && sha = commit && String.length sha = 40 ->
        let prefix = Printf.sprintf "grade-%s-c%d-a" node cycle in
        let start = Yojson.Safe.from_string job in
        let keys = match start with `Assoc fields -> List.map fst fields | _ -> [] in
        List.sort String.compare keys = ["job_id"; "ok"; "session_ids"]
        && positive_suffix prefix run && Tx.bool_of "ok" start
        && positive_suffix "bp3-job-" (str "job_id" start)
        && (match member "session_ids" start with
            | `List (_ :: _ as ids) ->
                List.length (List.sort_uniq compare ids) = List.length ids
                && List.for_all (matches_child run) ids
            | _ -> false)
    | _ -> false
  with Yojson.Json_error _ -> false

let helper_handoff_steps tx ~children ~quest ~node ~cycle ~commit ~upto =
  List.filter_map (fun sc ->
      match sc.sc_helper_output, sc.sc_end with
      | Some output, Some stop
        when sc.sc_start > 0. && sc.sc_start <= stop
             && sc.sc_start < upto +. 1. && stop >= upto
             && helper_proves_handoff ~children ~quest ~node ~cycle ~commit ~upto output ->
          Some sc.sc_step
      | _ -> None) tx.shell_calls

let casts_handoff tx ~quest ~node ~commit ~from ~upto =
  let call_results cid =
    List.filter (fun (rcid, _rtxt, is_err) -> rcid = cid && not is_err) tx.tool_result_texts in
  String.length commit >= 7
  && List.exists (fun sc ->
         sc_overlaps ~from ~upto sc
         &&
         let results = call_results sc.sc_id in
         let direct_match =
           Tx.casts_node sc.sc_cmd ~quest ~node
           && (Tx.contains sc.sc_cmd (String.sub commit 0 7)
               || List.exists (fun (_, rtxt, _) ->
                      result_matches_commit ~quest ~node ~commit rtxt)
                    results) in
         let receipt_match =
           edge_allows_handoff_receipt ~tool:sc.sc_tool sc.sc_cmd
           && List.exists (fun (_, rtxt, _) ->
                  result_proves_handoff ~quest ~node ~commit rtxt)
                results in
         direct_match || receipt_match)
       tx.shell_calls

type window_spend = {
  w_key : string;
  w_entries : entry list;
  w_tools : int;
  w_errors : int;
  w_bad : int;
  w_events : Tx.tool_event list;
  w_user_steps : (int * float) list;
}

let assign ?(helper_step = fun _ -> None) tx windows =
  let taken = Hashtbl.create 256 in
  let inside_f (_, from, upto) t = t >= from && t < upto +. 1. in
  let overlaps_f (_, from, upto) a b = a < upto +. 1. && Float.max a b >= from in
  let take k = not (Hashtbl.mem taken k) && (Hashtbl.replace taken k (); true) in
  let non_kickoff = match tx.s_user_steps with [] -> [] | _ :: rest -> rest in
  let parsed_entries =
    List.mapi (fun i e -> (i, e, Tx.seconds e.e_ts)) tx.entries in
  let first_pass =
    List.map (fun ((key, from, upto) as w) ->
        let events =
          List.filteri (fun i (e : Tx.tool_event) ->
              overlaps_f w e.te_start e.te_end && take ("e" ^ string_of_int i))
            tx.tool_events in
        let spanning_steps =
          let ev_steps = List.map (fun (e : Tx.tool_event) -> e.te_step) events in
          let sc_steps =
            List.filter_map (fun sc ->
                if sc_overlaps ~from ~upto sc then Some sc.sc_step else None)
              tx.shell_calls in
          ev_steps @ sc_steps in
        let entries =
          parsed_entries
          |> List.filter_map (fun (i, e, ts_opt) ->
                 let in_w =
                   (match ts_opt with Some t -> inside_f w t | None -> false)
                   || List.mem e.e_step spanning_steps in
                 if in_w && take ("m" ^ string_of_int i) then Some e else None) in
        let errors = List.length (List.filter (fun (e : Tx.tool_event) -> e.te_error) events) in
        let bad =
          List.filteri (fun i (_, ts_opt) ->
              (match ts_opt with Some t -> inside_f w t | None -> false)
              && take ("b" ^ string_of_int i))
            tx.bad_usages in
        let min_step =
          Tx.min_int_opt (List.map (fun (e : Tx.tool_event) -> e.te_step) events) in
        let handoff_step =
          Tx.max_int_opt
            (List.filter_map (fun sc ->
                 if sc_overlaps ~from ~upto sc
                    && (Tx.extract_edge_tag sc.sc_cmd = Some "handoff"
                        || (edge_allows_handoff_receipt ~tool:sc.sc_tool sc.sc_cmd
                            && List.exists (fun (rcid, rtxt, is_err) ->
                                   rcid = sc.sc_id && not is_err && result_is_handoff_receipt rtxt)
                                 tx.tool_result_texts))
                    && take ("h" ^ sc.sc_id)
                 then Some sc.sc_step
                 else None) tx.shell_calls) in
        let handoff_step = match helper_step key with
          | Some _ as step -> step
          | None -> handoff_step in
        (w, key, entries, events, errors, bad, min_step, handoff_step))
      windows in
  let next_los =
    Tx.next_min_steps (List.map (fun (_, _, _, _, _, _, min_step, _) -> min_step) first_pass) in
  List.map2 (fun (w, key, entries, events, errors, bad, min_step, handoff_step) next_min_step ->
      let usteps =
        List.filteri (fun i (step, at) ->
            inside_f w at
            && Tx.step_in_bounds ~min_step ~handoff_step ~next_min_step step
            && take ("u" ^ string_of_int i))
          non_kickoff in
      { w_key = key; w_entries = entries; w_tools = List.length events; w_errors = errors;
        w_bad = List.length bad; w_events = events; w_user_steps = usteps })
    first_pass next_los

let author_cost entries tool_calls tool_errors =
  let sum f = List.fold_left (fun acc e -> acc + f e.e_usage) 0 entries in
  let last = List.find_opt (fun e -> e.e_assistant) (List.rev entries) in
  let turns = List.length (List.filter (fun e -> e.e_assistant) entries) in
  { Tx.wall_s = 0.; active_s = 0.; tool_calls;
    context_end = (match last with
        | Some e -> e.e_usage.input + e.e_usage.cache_read + e.e_usage.cache_write + e.e_usage.output
        | None -> 0);
    tokens_in = sum (fun u -> u.input);
    tokens_out = sum (fun u -> u.output);
    tokens_cache_read = sum (fun u -> u.cache_read);
    tokens_cache_write = sum (fun u -> u.cache_write);
    model = (match last with
        | Some e -> if Metrics.model_ok e.e_model then e.e_model else "other"
        | None -> "unknown");
    tool_s = 0.; tool_errors; turns }

type window_times = { t_wall : float; t_active : float; t_tool : float }

let window_times tx ~from ~upto =
  let inside t = t >= from && t < upto +. 1. in
  let stamps = List.filter inside tx.stamps in
  let spans = List.filter (fun (a, b) -> a < upto +. 1. && Float.max a b >= from) tx.tool_spans in
  let win_spans = Tx.inter spans [ (from, upto) ] in
  { t_wall = Float.max 0. (upto -. from);
    t_active = if upto > from then Tx.active_seconds ~tool_spans:win_spans stamps else 0.;
    t_tool = Tx.ms (Tx.measure win_spans) }

(* ---------- full-session human interactions & step query (warden-planned-gates session.1) ---------- *)

let ask_answer_of_result_text raw =
  let trimmed = String.trim raw in
  if trimmed = "" then None
  else
    match (try Some (Yojson.Safe.from_string trimmed) with Yojson.Json_error _ -> None) with
    | Some (`Assoc _ as j) ->
        if Tx.bool_of "answered" j then
          let ff = String.trim (str "freeform" j) in
          let sel = String.trim (str "selection" j) in
          if ff <> "" then Some ff
          else if sel <> "" then Some sel
          else None
        else None
    | _ -> None

let parse_interactions text =
  let turns = ref [] in
  let last_agent = ref "" in
  let recent_edges = ref [] in
  let pending_ask = Hashtbl.create 16 in
  let add_edge e =
    if not (List.mem e !recent_edges) then recent_edges := !recent_edges @ [ e ] in
  List.iteri (fun line_idx line ->
      if String.trim line <> "" then
        match (try Some (Yojson.Safe.from_string line) with Yojson.Json_error _ -> None) with
        | Some (`Assoc _ as j) when str "type" j = "message" ->
            let ts = str "timestamp" j in
            let step = line_idx + 1 in
            let m = member "message" j in
            (match str "role" m with
             | "user" ->
                 let txt = String.trim (text_of (member "content" m)) in
                 if txt <> "" then begin
                   let at = Option.value (Tx.seconds ts) ~default:0. in
                   turns := {
                     Tx.ht_step = step; ht_ts = at; ht_iso = ts;
                     ht_source = "user_input";
                     ht_agent_asked = Tx.clip ~max_chars:300 !last_agent;
                     ht_human_said = Tx.clip ~max_chars:1000 txt;
                     ht_nearby_edges = !recent_edges;
                   } :: !turns;
                   recent_edges := []
                 end
             | "assistant" ->
                 let content = member "content" m in
                 let txt = String.trim (text_of content) in
                 if txt <> "" then last_agent := txt;
                 (match content with
                  | `List blocks ->
                      List.iter (fun b ->
                          if str "type" b = "toolCall" then begin
                            let name = str "name" b in
                            let cid = str "id" b in
                            let args = member "arguments" b in
                            if (name = "ask_question" || name = "AskUserQuestion") && cid <> "" then begin
                              let prompt = String.trim (str "prompt" args) in
                              let asked = if prompt <> "" then prompt else !last_agent in
                              Hashtbl.replace pending_ask cid (asked, !recent_edges);
                              recent_edges := []
                            end else
                              let cmd = shell_payload ~name args in
                              match Tx.extract_edge_tag cmd with Some e -> add_edge e | None -> ()
                          end) blocks
                  | _ -> ())
             | "toolResult" ->
                 let cid = str "toolCallId" m in
                 (match Hashtbl.find_opt pending_ask cid with
                  | Some (asked, edges) ->
                      Hashtbl.remove pending_ask cid;
                      if not (Tx.bool_of "isError" m) then
                        let rtxt = text_of (member "content" m) in
                        (match ask_answer_of_result_text rtxt with
                         | Some ans ->
                             let at = Option.value (Tx.seconds ts) ~default:0. in
                             turns := {
                               Tx.ht_step = step; ht_ts = at; ht_iso = ts;
                               ht_source = "ask_question";
                               ht_agent_asked = Tx.clip ~max_chars:300 asked;
                               ht_human_said = Tx.clip ~max_chars:1000 ans;
                               ht_nearby_edges = edges;
                             } :: !turns
                         | None -> ())
                  | None -> ())
             | _ -> ())
        | _ -> ())
    (String.split_on_char '\n' text);
  List.rev !turns

let query_window ~around ~window text =
  let steps = ref [] in
  List.iteri (fun line_idx line ->
      if String.trim line <> "" then
        match (try Some (Yojson.Safe.from_string line) with _ -> None) with
        | Some (`Assoc _ as j) when str "type" j = "message" ->
            let ts = str "timestamp" j in
            let step = line_idx + 1 in
            let m = member "message" j in
            let content = member "content" m in
            let (role, raw_text) = match str "role" m with
              | "user" -> ("user", text_of content)
              | "assistant" ->
                  let txt = text_of content in
                  if String.trim txt <> "" then ("assistant", txt)
                  else
                    let calls = match content with
                      | `List blocks ->
                          blocks
                          |> List.filter_map (fun b ->
                                 if str "type" b = "toolCall" then Some (str "name" b) else None)
                          |> String.concat ", "
                      | _ -> "" in
                    ("tool_call", calls)
              | "toolResult" -> ("tool_result", text_of content)
              | _ -> ("system", text_of content) in
            steps := { Tx.qs_step = step; qs_ts = ts; qs_role = role;
                       qs_text = Tx.clip ~max_chars:2000 raw_text } :: !steps
        | _ -> ())
    (String.split_on_char '\n' text);
  Tx.filter_window ~around ~window (List.rev !steps)
