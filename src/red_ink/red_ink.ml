(* red_ink — pure OCaml slice FSM, 5/8-turn + 2-pivot + 2-back circuit breaker,
   flat normalized baseline rewrite ratio, and status renderers for `bp3 red-ink`
   (Ticket #35, recursive map red-ink thaw). Zero I/O, zero mutable refs. *)

type target_kind = Quest | Map

let target_kind_to_string = function
  | Quest -> "quest"
  | Map -> "map"

let target_kind_of_string = function
  | "quest" -> Some Quest
  | "map" -> Some Map
  | _ -> None

type event_kind = Start | Tick | Advance | Back | Resume | Finish | Cancel

let event_kind_to_string = function
  | Start -> "start"
  | Tick -> "tick"
  | Advance -> "advance"
  | Back -> "back"
  | Resume -> "resume"
  | Finish -> "finish"
  | Cancel -> "cancel"

let event_kind_of_string = function
  | "start" -> Some Start
  | "tick" -> Some Tick
  | "advance" -> Some Advance
  | "back" -> Some Back
  | "resume" -> Some Resume
  | "finish" -> Some Finish
  | "cancel" -> Some Cancel
  | _ -> None

type breaker_state = Clear | Warn | Pause_and_reflect

let breaker_state_to_string = function
  | Clear -> "clear"
  | Warn -> "warn"
  | Pause_and_reflect -> "pause_and_reflect"

let action_of_breaker = function
  | Clear -> "CONTINUE"
  | Warn -> "WARN_SLOW_SLICE"
  | Pause_and_reflect -> "PAUSE_AND_REFLECT"

type event = {
  ev_seq : int;
  ev_kind : event_kind;
  ev_slice : string;
  ev_payload_json : string;
  ev_artifact_sha256 : string;
  ev_ts : string;
}

type lgtm_record = {
  lg_slice : string;
  lg_quote : string;
  lg_ts : string;
  lg_sha256 : string;
}

type spec_metrics = {
  sm_active_items : int;
  sm_surface_count : int;
  sm_compact_bytes : int;
}

type session = {
  s_target_kind : target_kind;
  s_target_slug : string;
  s_scope : string;
  s_slices : string list;
  s_current_slice : string;
  s_turns_in_slice : int;
  s_pivots_in_slice : int;
  s_back_count : int;
  s_oscillations : int;
  s_breaker_state : breaker_state;
  s_lgtm_history : lgtm_record list;
  s_copied_files : string list;
  s_baseline_items : string list;
  s_baseline_metrics : spec_metrics option;
  s_shape_lgtm_items : string list option;
  s_shape_lgtm_metrics : spec_metrics option;
  s_session_ids : string list;
  s_last_round_ts : float option;
  s_last_seq : int;
  s_last_shape_hash : string;
  s_artifact_sha256 : string;
  s_finished : bool;
  s_canceled : bool;
}

type unrecorded_warning = {
  uw_code : string;
  uw_slice : string;
  uw_count : int;
  uw_step_refs : int list;
}

let base_slices =
  [ "shape"; "output"; "inputs"; "data"; "state"; "functions"; "layout"; "names"; "concepts"; "plan" ]

let slices_for_quest () = base_slices @ [ "settled" ]

let slices_for_map ~map_only proposed_quests_in_wave_order =
  let sub_slices =
    if map_only then []
    else List.map (fun q -> "plan:" ^ q) proposed_quests_in_wave_order in
  base_slices @ sub_slices @ [ "settled" ]

(* Single source of truth for breaker thresholds (reused directly by Warden Layer 1). *)
let eval_breaker ~turns ~pivots ~oscillations =
  if turns >= 8 || pivots >= 2 || oscillations >= 2 then Pause_and_reflect
  else if turns >= 5 then Warn
  else Clear

(* ---------- flat normalized baseline diff over shape + scope ---------- *)

let normalize_item s =
  s
  |> String.lowercase_ascii
  |> String.map (fun c -> if c = '\t' || c = '\n' || c = '\r' then ' ' else c)
  |> String.split_on_char ' '
  |> List.filter (fun w -> w <> "")
  |> String.concat " "

let json_str_list_opt j key =
  match Json_decode.assoc_opt key j with
  | Some (`List xs) ->
      List.filter_map (function `String s -> Some s | _ -> None) xs
  | _ -> []

let json_str_opt j key =
  match Json_decode.assoc_opt key j with
  | Some (`String s) -> [ s ]
  | _ -> []

let normalize_non_empty xs =
  xs
  |> List.map normalize_item
  |> List.filter (fun s -> s <> "")

let extract_shape_active chapters_opt =
  match Option.bind chapters_opt (Json_decode.assoc_opt "shape") with
  | Some (`Assoc _ as sh) ->
      (json_str_opt sh "problem"
       @ json_str_opt sh "goal"
       @ json_str_list_opt sh "success_picture")
      |> normalize_non_empty
  | _ -> []

let extract_scope_in chapters_opt =
  match Option.bind chapters_opt (Json_decode.assoc_opt "scope") with
  | Some (`Assoc _ as sc) ->
      json_str_list_opt sc "in" |> normalize_non_empty
  | _ -> []

let extract_scope_out chapters_opt =
  match Option.bind chapters_opt (Json_decode.assoc_opt "scope") with
  | Some (`Assoc _ as sc) ->
      json_str_list_opt sc "out" |> normalize_non_empty
  | _ -> []

let extract_contract_surfaces chapters_opt =
  match Option.bind chapters_opt (Json_decode.assoc_opt "contract") with
  | Some (`Assoc _ as ct) ->
      (json_str_list_opt ct "inputs"
       @ json_str_list_opt ct "outputs"
       @ json_str_list_opt ct "error_codes")
      |> normalize_non_empty
  | _ -> []

let flatten_shape_scope raw_json =
  try
    let root = Yojson.Safe.from_string raw_json in
    let chapters_opt = Json_decode.assoc_opt "chapters" root in
    extract_shape_active chapters_opt
    @ extract_scope_in chapters_opt
    @ extract_scope_out chapters_opt
  with Yojson.Json_error _ -> []

(* Active-spec metrics (Ticket #47): strictly projects active chapters.shape
   fields + chapters.scope.in + chapters.contract.{inputs,outputs,error_codes},
   excluding scope.out, design, decisions, red_chair, preflight_research, and
   nodes. Joining normalized strings by single space makes sm_compact_bytes
   immune to JSON pretty-printing AND run-on sentence merging Goodharting. *)
let spec_metrics_of_json raw_json =
  try
    let root = Yojson.Safe.from_string raw_json in
    let chapters_opt = Json_decode.assoc_opt "chapters" root in
    let shape_active = extract_shape_active chapters_opt in
    let scope_in = extract_scope_in chapters_opt in
    let surfaces = extract_contract_surfaces chapters_opt in
    let active_items = List.length shape_active + List.length scope_in in
    let surface_count = List.length surfaces in
    let all_active = shape_active @ scope_in @ surfaces in
    let compact_bytes =
      if all_active = [] then 0
      else String.length (String.concat " " all_active) in
    Some {
      sm_active_items = active_items;
      sm_surface_count = surface_count;
      sm_compact_bytes = compact_bytes;
    }
  with Yojson.Json_error _ -> None

let spec_metrics_to_json (m : spec_metrics) =
  `Assoc [
    ("active_items", `Int m.sm_active_items);
    ("surface_count", `Int m.sm_surface_count);
    ("compact_bytes", `Int m.sm_compact_bytes);
  ]

let spec_metrics_of_yojson j =
  let open Json_decode in
  let dec =
    object_ ~scope:"baseline_metrics"
      (let+ sm_active_items = field "active_items" (int ~field:"active_items")
       and+ sm_surface_count = field "surface_count" (int ~field:"surface_count")
       and+ sm_compact_bytes = field "compact_bytes" (int ~field:"compact_bytes") in
       { sm_active_items; sm_surface_count; sm_compact_bytes }) in
  Result.to_option (dec j)

let is_simplification_cut ~baseline ~current =
  baseline.sm_compact_bytes > 0
  && current.sm_compact_bytes > 0
  && current.sm_compact_bytes < baseline.sm_compact_bytes
  && current.sm_active_items <= baseline.sm_active_items
  && current.sm_surface_count <= baseline.sm_surface_count
  && (current.sm_surface_count < baseline.sm_surface_count
      || current.sm_active_items < baseline.sm_active_items)

let shape_scope_hash raw_json =
  let items = flatten_shape_scope raw_json in
  if items = [] then ""
  else Digest.to_hex (Digest.string (String.concat "\n" items))

type item_diff = {
  di_dropped : string list;
  di_added : string list;
  di_ratio : float;
}

let diff_items ~baseline ~current =
  let b = List.map normalize_item baseline |> List.filter (fun s -> s <> "") in
  let c = List.map normalize_item current |> List.filter (fun s -> s <> "") in
  let denom = max (List.length b) (List.length c) in
  if denom = 0 || b = [] then { di_dropped = []; di_added = []; di_ratio = 0.0 }
  else
    let di_dropped = List.filter (fun x -> not (List.mem x c)) b in
    let di_added = List.filter (fun x -> not (List.mem x b)) c in
    let di_ratio =
      float_of_int (max (List.length di_dropped) (List.length di_added)) /. float_of_int denom in
    { di_dropped; di_added; di_ratio }

let baseline_rewrite_ratio ~baseline ~current =
  (diff_items ~baseline ~current).di_ratio

(* ---------- payload helpers ---------- *)

let parse_payload raw =
  try Yojson.Safe.from_string raw
  with Yojson.Json_error _ -> `Assoc []

let p_str j k =
  match Json_decode.assoc_opt k j with
  | Some (`String s) -> s
  | _ -> ""

let p_str_opt j k =
  match Json_decode.assoc_opt k j with
  | Some (`String s) when String.trim s <> "" -> Some (String.trim s)
  | _ -> None

let p_bool j k =
  match Json_decode.assoc_opt k j with
  | Some (`Bool b) -> b
  | _ -> false

let p_str_list j k =
  match Json_decode.assoc_opt k j with
  | Some (`List xs) -> List.filter_map (function `String s -> Some s | _ -> None) xs
  | _ -> []

(* ---------- pure event fold ---------- *)

let latest_run_events (events : event list) =
  let rec go acc = function
    | [] -> List.rev acc
    | (ev :: rest) when ev.ev_kind = Start -> go [ ev ] rest
    | ev :: rest -> go (ev :: acc) rest in
  go [] events

let append_session_id ids = function
  | Some s ->
      let s = String.trim s in
      if s = "" || List.mem s ids then ids else ids @ [ s ]
  | None -> ids

let init_from_start ~target_kind ~target_slug (ev : event) =
  if ev.ev_kind <> Start then Error "first event in red-ink run must be start"
  else
    let pj = parse_payload ev.ev_payload_json in
    let scope =
      match p_str_opt pj "scope" with
      | Some s -> s
      | None -> target_kind_to_string target_kind in
    let slices =
      match p_str_list pj "slices" with
      | [] -> slices_for_quest ()
      | xs -> xs in
    let start_slice = if ev.ev_slice <> "" then ev.ev_slice else List.hd slices in
    Ok {
      s_target_kind = target_kind;
      s_target_slug = target_slug;
      s_scope = scope;
      s_slices = slices;
      s_current_slice = start_slice;
      s_turns_in_slice = 0;
      s_pivots_in_slice = 0;
      s_back_count = 0;
      s_oscillations = 0;
      s_breaker_state = Clear;
      s_lgtm_history = [];
      s_copied_files = p_str_list pj "copied_files";
      s_baseline_items = p_str_list pj "baseline_items";
      s_baseline_metrics = Option.bind (Json_decode.assoc_opt "baseline_metrics" pj) spec_metrics_of_yojson;
      s_shape_lgtm_items = None;
      s_shape_lgtm_metrics = None;
      s_session_ids = append_session_id [] (p_str_opt pj "session_id");
      s_last_round_ts = Tx.seconds ev.ev_ts;
      s_last_seq = ev.ev_seq;
      s_last_shape_hash = p_str pj "shape_hash";
      s_artifact_sha256 = ev.ev_artifact_sha256;
      s_finished = false;
      s_canceled = false;
    }

let round_ts_of (ev : event) fallback =
  match Tx.seconds ev.ev_ts with
  | Some _ as t -> t
  | None -> fallback

let sha_of (ev : event) (sess : session) =
  if ev.ev_artifact_sha256 <> "" then ev.ev_artifact_sha256 else sess.s_artifact_sha256

let apply_event (sess : session) (ev : event) =
  let pj = parse_payload ev.ev_payload_json in
  let next_sha = sha_of ev sess in
  let next_sids = append_session_id sess.s_session_ids (p_str_opt pj "session_id") in
  match ev.ev_kind with
  | Start ->
      (match init_from_start ~target_kind:sess.s_target_kind ~target_slug:sess.s_target_slug ev with
       | Ok s -> s
       | Error _ -> { sess with s_session_ids = next_sids; s_last_seq = ev.ev_seq; s_artifact_sha256 = next_sha })
  | Tick ->
      let is_pivot = p_bool pj "is_pivot" in
      let turns = sess.s_turns_in_slice + 1 in
      let pivots = sess.s_pivots_in_slice + (if is_pivot then 1 else 0) in
      let breaker = eval_breaker ~turns ~pivots ~oscillations:sess.s_oscillations in
      let next_hash =
        match p_str_opt pj "shape_hash" with
        | Some h -> h
        | None -> sess.s_last_shape_hash in
      { sess with
        s_turns_in_slice = turns;
        s_pivots_in_slice = pivots;
        s_breaker_state = breaker;
        s_session_ids = next_sids;
        s_last_round_ts = round_ts_of ev sess.s_last_round_ts;
        s_last_shape_hash = next_hash;
        s_artifact_sha256 = next_sha;
        s_last_seq = ev.ev_seq }
  | Advance ->
      let quote = p_str pj "owner_quote" in
      let from_slice =
        match p_str_opt pj "from_slice" with
        | Some s -> s
        | None -> sess.s_current_slice in
      let rec_entry = {
        lg_slice = from_slice;
        lg_quote = quote;
        lg_ts = ev.ev_ts;
        lg_sha256 = ev.ev_artifact_sha256;
      } in
      let next_hash =
        match p_str_opt pj "shape_hash" with
        | Some h -> h
        | None -> sess.s_last_shape_hash in
      let is_first_shape_advance =
        from_slice = "shape"
        && not (List.exists (fun (r : lgtm_record) -> r.lg_slice = "shape") sess.s_lgtm_history) in
      let (shape_lgtm_items, shape_lgtm_metrics) =
        if is_first_shape_advance then
          let items_opt =
            match Json_decode.assoc_opt "baseline_items" pj with
            | Some (`List _) -> Some (p_str_list pj "baseline_items")
            | _ -> None in
          let metrics_opt =
            Option.bind (Json_decode.assoc_opt "baseline_metrics" pj) spec_metrics_of_yojson in
          (items_opt, metrics_opt)
        else (sess.s_shape_lgtm_items, sess.s_shape_lgtm_metrics) in
      { sess with
        s_current_slice = ev.ev_slice;
        s_turns_in_slice = 0;
        s_pivots_in_slice = 0;
        s_breaker_state = Clear;
        s_lgtm_history = sess.s_lgtm_history @ [ rec_entry ];
        s_shape_lgtm_items = shape_lgtm_items;
        s_shape_lgtm_metrics = shape_lgtm_metrics;
        s_session_ids = next_sids;
        s_last_round_ts = round_ts_of ev sess.s_last_round_ts;
        s_last_shape_hash = next_hash;
        s_artifact_sha256 = next_sha;
        s_last_seq = ev.ev_seq }
  | Back ->
      let back_count = sess.s_back_count + 1 in
      let oscillations = sess.s_oscillations + 1 in
      let breaker = eval_breaker ~turns:0 ~pivots:0 ~oscillations in
      let next_hash =
        match p_str_opt pj "shape_hash" with
        | Some h -> h
        | None -> sess.s_last_shape_hash in
      { sess with
        s_current_slice = ev.ev_slice;
        s_turns_in_slice = 0;
        s_pivots_in_slice = 0;
        s_back_count = back_count;
        s_oscillations = oscillations;
        s_breaker_state = breaker;
        s_session_ids = next_sids;
        s_last_round_ts = round_ts_of ev sess.s_last_round_ts;
        s_last_shape_hash = next_hash;
        s_artifact_sha256 = next_sha;
        s_last_seq = ev.ev_seq }
  | Resume ->
      let next_hash =
        match p_str_opt pj "shape_hash" with
        | Some h -> h
        | None -> sess.s_last_shape_hash in
      { sess with
        s_turns_in_slice = 0;
        s_pivots_in_slice = 0;
        s_oscillations = 0;
        s_breaker_state = Clear;
        s_session_ids = next_sids;
        s_last_round_ts = round_ts_of ev sess.s_last_round_ts;
        s_last_shape_hash = next_hash;
        s_artifact_sha256 = next_sha;
        s_last_seq = ev.ev_seq }
  | Finish ->
      { sess with
        s_current_slice = "settled";
        s_breaker_state = Clear;
        s_session_ids = next_sids;
        s_artifact_sha256 = next_sha;
        s_finished = true;
        s_last_seq = ev.ev_seq }
  | Cancel ->
      { sess with
        s_breaker_state = Clear;
        s_session_ids = next_sids;
        s_artifact_sha256 = next_sha;
        s_canceled = true;
        s_last_seq = ev.ev_seq }

let fold ~target_kind ~target_slug (events : event list) =
  match latest_run_events events with
  | [] -> Error "no red-ink events"
  | start_ev :: rest ->
      Result.map
        (fun s0 -> List.fold_left apply_event s0 rest)
        (init_from_start ~target_kind ~target_slug start_ev)

let is_open (sess : session) = not sess.s_finished && not sess.s_canceled

(* ---------- live non-blocking unrecorded-rounds guard (Ticket #91) ---------- *)

let default_unrecorded_threshold = 3
let unrecorded_skew_s = 2.0

let is_cold_turns = function
  | first :: _ -> Tx.is_cold_subagent_prompt first.Tx.ht_human_said
  | [] -> false

let unrecorded_rounds_warning ?(threshold = default_unrecorded_threshold)
    (sess : session) (turns : Tx.human_turn list) : unrecorded_warning option =
  if not (is_open sess) || sess.s_current_slice = "settled" || is_cold_turns turns then None
  else
    match sess.s_last_round_ts with
    | None -> None
    | Some last_ts ->
        let cutoff = last_ts +. unrecorded_skew_s in
        let unrecorded =
          List.filter (fun (ht : Tx.human_turn) -> ht.ht_ts > cutoff) turns in
        let count = List.length unrecorded in
        if count < threshold then None
        else
          let step_refs = List.map (fun (ht : Tx.human_turn) -> ht.ht_step) unrecorded in
          Some {
            uw_code = "W_UNRECORDED_ROUNDS";
            uw_slice = sess.s_current_slice;
            uw_count = count;
            uw_step_refs = step_refs;
          }

let format_unrecorded_warning (w : unrecorded_warning) =
  let steps = w.uw_step_refs |> List.map string_of_int |> String.concat "," in
  Printf.sprintf
    "%s: %d unrecorded owner turns since last round in slice %s (steps %s) — run `bp3 red-ink tick <target>` after each owner response"
    w.uw_code w.uw_count w.uw_slice steps

let unrecorded_warning_to_json (w : unrecorded_warning) =
  `Assoc [
    ("code", `String w.uw_code);
    ("slice", `String w.uw_slice);
    ("count", `Int w.uw_count);
    ("step_refs", `List (List.map (fun s -> `Int s) w.uw_step_refs));
    ("message", `String (format_unrecorded_warning w));
  ]

(* ---------- pure FSM transition planners ---------- *)

let slice_index slices target =
  let rec go i = function
    | [] -> None
    | x :: _ when x = target -> Some i
    | _ :: rest -> go (i + 1) rest in
  go 0 slices

let next_slice_of (sess : session) =
  match slice_index sess.s_slices sess.s_current_slice with
  | None -> None
  | Some idx -> List.nth_opt sess.s_slices (idx + 1)

type transition_cmd =
  | Cmd_tick of { pivot_note : string option; shape_hash : string }
  | Cmd_advance of {
      owner_quote : string;
      shape_hash : string;
      baseline_items : string list option;
      baseline_metrics : spec_metrics option;
    }
  | Cmd_back of { target_slice : string; reason : string; shape_hash : string }
  | Cmd_resume of { diagnosis : string; owner_quote : string; shape_hash : string }
  | Cmd_finish of { cancel : bool }

let opt_str_pair k = function
  | Some s when String.trim s <> "" -> [ (k, `String (String.trim s)) ]
  | _ -> []

let non_empty_str_pair k s =
  if String.trim s = "" then [] else [ (k, `String (String.trim s)) ]

let make_start_event ~seq ~scope ~slices ~copied_files ~baseline_items ?baseline_metrics ~shape_hash
    ?session_id ~artifact_sha256 ~ts () =
  let metrics_pair =
    match baseline_metrics with
    | Some m -> [ ("baseline_metrics", spec_metrics_to_json m) ]
    | None -> [] in
  let payload =
    `Assoc ([
      ("scope", `String scope);
      ("slices", `List (List.map (fun s -> `String s) slices));
      ("copied_files", `List (List.map (fun s -> `String s) copied_files));
      ("baseline_items", `List (List.map (fun s -> `String s) baseline_items));
    ] @ metrics_pair
      @ non_empty_str_pair "shape_hash" shape_hash
      @ opt_str_pair "session_id" session_id) in
  let first_slice = match slices with s :: _ -> s | [] -> "shape" in
  {
    ev_seq = seq;
    ev_kind = Start;
    ev_slice = first_slice;
    ev_payload_json = Yojson.Safe.to_string payload;
    ev_artifact_sha256 = artifact_sha256;
    ev_ts = ts;
  }

let transition ?session_id ~artifact_sha256 ~ts (sess : session) cmd =
  if not (is_open sess) then
    Error (Names.e_illegal_edge, "red-ink session is already closed (" ^ sess.s_target_slug ^ ")")
  else
    let next_seq = sess.s_last_seq + 1 in
    let sid_pair = opt_str_pair "session_id" session_id in
    match cmd with
    | Cmd_tick { pivot_note; shape_hash } ->
        let shape_mutated_post_shape =
          sess.s_current_slice <> "shape"
          && shape_hash <> ""
          && sess.s_last_shape_hash <> ""
          && shape_hash <> sess.s_last_shape_hash in
        let has_note =
          match pivot_note with Some s when String.trim s <> "" -> true | _ -> false in
        let is_pivot = has_note || shape_mutated_post_shape in
        let turns = sess.s_turns_in_slice + 1 in
        let pivots = sess.s_pivots_in_slice + (if is_pivot then 1 else 0) in
        let breaker = eval_breaker ~turns ~pivots ~oscillations:sess.s_oscillations in
        let payload =
          `Assoc ([
            ("turns_in_slice", `Int turns);
            ("pivots_in_slice", `Int pivots);
            ("is_pivot", `Bool is_pivot);
            ("breaker_state", `String (breaker_state_to_string breaker));
          ] @ opt_str_pair "pivot_note" pivot_note
            @ non_empty_str_pair "shape_hash" shape_hash
            @ sid_pair) in
        Ok {
          ev_seq = next_seq;
          ev_kind = Tick;
          ev_slice = sess.s_current_slice;
          ev_payload_json = Yojson.Safe.to_string payload;
          ev_artifact_sha256 = artifact_sha256;
          ev_ts = ts;
        }
    | Cmd_advance { owner_quote; shape_hash; baseline_items; baseline_metrics } ->
        let q = String.trim owner_quote in
        if sess.s_breaker_state = Pause_and_reflect then
          Error (Names.e_illegal_edge,
                 "circuit breaker is PAUSE_AND_REFLECT; run `bp3 red-ink resume` with --diagnosis and --owner-quote first")
        else if String.length q < 2 then
          Error (Names.e_illegal_edge,
                 "--owner-quote must contain a verbatim owner approval quote (>= 2 non-space chars)")
        else
          (match next_slice_of sess with
           | None ->
               Error (Names.e_illegal_edge,
                      "already at final slice (" ^ sess.s_current_slice ^ "); run `bp3 red-ink finish`")
           | Some nxt ->
               let snap_pairs =
                 if sess.s_current_slice <> "shape" then []
                 else
                   (match baseline_items with
                    | Some items -> [ ("baseline_items", `List (List.map (fun s -> `String s) items)) ]
                    | None -> [])
                   @ (match baseline_metrics with
                      | Some m -> [ ("baseline_metrics", spec_metrics_to_json m) ]
                      | None -> []) in
               let payload =
                 `Assoc ([
                   ("from_slice", `String sess.s_current_slice);
                   ("owner_quote", `String q);
                 ] @ snap_pairs
                   @ non_empty_str_pair "shape_hash" shape_hash
                   @ sid_pair) in
               Ok {
                 ev_seq = next_seq;
                 ev_kind = Advance;
                 ev_slice = nxt;
                 ev_payload_json = Yojson.Safe.to_string payload;
                 ev_artifact_sha256 = artifact_sha256;
                 ev_ts = ts;
               })
    | Cmd_back { target_slice; reason; shape_hash } ->
        let r = String.trim reason in
        if r = "" then
          Error (Names.e_illegal_edge, "bp3 red-ink back requires non-empty --reason")
        else
          (match slice_index sess.s_slices target_slice, slice_index sess.s_slices sess.s_current_slice with
           | None, _ ->
               Error (Names.e_illegal_edge,
                      Printf.sprintf "unknown slice %S (valid: %s)" target_slice (String.concat ", " sess.s_slices))
           | Some ti, Some ci when ti < ci ->
               let payload =
                 `Assoc ([
                   ("from_slice", `String sess.s_current_slice);
                   ("reason", `String r);
                 ] @ non_empty_str_pair "shape_hash" shape_hash
                   @ sid_pair) in
               Ok {
                 ev_seq = next_seq;
                 ev_kind = Back;
                 ev_slice = target_slice;
                 ev_payload_json = Yojson.Safe.to_string payload;
                 ev_artifact_sha256 = artifact_sha256;
                 ev_ts = ts;
               }
           | _ ->
               Error (Names.e_illegal_edge,
                      Printf.sprintf "cannot jump back from %S to %S (must be an earlier slice)"
                        sess.s_current_slice target_slice))
    | Cmd_resume { diagnosis; owner_quote; shape_hash } ->
        let d = String.trim diagnosis and q = String.trim owner_quote in
        if sess.s_breaker_state <> Pause_and_reflect then
          Error (Names.e_illegal_edge,
                 "circuit breaker is not PAUSE_AND_REFLECT; resume is only valid when paused")
        else if d = "" then
          Error (Names.e_illegal_edge, "bp3 red-ink resume requires non-empty --diagnosis")
        else if String.length q < 2 then
          Error (Names.e_illegal_edge,
                 "bp3 red-ink resume requires verbatim --owner-quote (>= 2 non-space chars)")
        else
          let payload =
            `Assoc ([
              ("diagnosis", `String d);
              ("owner_quote", `String q);
            ] @ non_empty_str_pair "shape_hash" shape_hash
              @ sid_pair) in
          Ok {
            ev_seq = next_seq;
            ev_kind = Resume;
            ev_slice = sess.s_current_slice;
            ev_payload_json = Yojson.Safe.to_string payload;
            ev_artifact_sha256 = artifact_sha256;
            ev_ts = ts;
          }
    | Cmd_finish { cancel } ->
        if cancel then
          Ok {
            ev_seq = next_seq;
            ev_kind = Cancel;
            ev_slice = sess.s_current_slice;
            ev_payload_json = Yojson.Safe.to_string (`Assoc ([ ("canceled", `Bool true) ] @ sid_pair));
            ev_artifact_sha256 = artifact_sha256;
            ev_ts = ts;
          }
        else if sess.s_breaker_state = Pause_and_reflect then
          Error (Names.e_illegal_edge,
                 "circuit breaker is PAUSE_AND_REFLECT; resume or pass --cancel before finishing")
        else
          Ok {
            ev_seq = next_seq;
            ev_kind = Finish;
            ev_slice = "settled";
            ev_payload_json = Yojson.Safe.to_string (`Assoc ([ ("adopted", `Bool true) ] @ sid_pair));
            ev_artifact_sha256 = artifact_sha256;
            ev_ts = ts;
          }

(* ---------- renderers ---------- *)

let lgtm_to_json (r : lgtm_record) =
  `Assoc [
    ("slice", `String r.lg_slice);
    ("owner_quote", `String r.lg_quote);
    ("ts", `String r.lg_ts);
    ("artifact_sha256", `String r.lg_sha256);
  ]

let render_status_json ?downstream_dependents ?artifact_sha256 ?graph_digest ?(warnings = []) (sess : session) =
  let sha =
    match artifact_sha256 with
    | Some s when s <> "" -> s
    | _ -> sess.s_artifact_sha256 in
  let dg_pair =
    match graph_digest with
    | Some d when d <> "" -> [ ("graph_digest", `String d) ]
    | _ -> [] in
  let deps_pair =
    match downstream_dependents with
    | Some deps -> [ ("downstream_dependents", `List (List.map (fun s -> `String s) deps)) ]
    | None -> [] in
  let warnings_pair =
    if warnings = [] then []
    else [ ("warnings", `List (List.map unrecorded_warning_to_json warnings)) ] in
  `Assoc ([
    ("ok", `Bool true);
    ("target_kind", `String (target_kind_to_string sess.s_target_kind));
    ("target_slug", `String sess.s_target_slug);
    ("scope", `String sess.s_scope);
    ("slices", `List (List.map (fun s -> `String s) sess.s_slices));
    ("current_slice", `String sess.s_current_slice);
    ("turns_in_slice", `Int sess.s_turns_in_slice);
    ("pivots_in_slice", `Int sess.s_pivots_in_slice);
    ("back_count", `Int sess.s_back_count);
    ("breaker_state", `String (breaker_state_to_string sess.s_breaker_state));
    ("action", `String (action_of_breaker sess.s_breaker_state));
    ("artifact_sha256", `String sha);
  ] @ dg_pair @ [
    ("lgtm_history", `List (List.map lgtm_to_json sess.s_lgtm_history));
    ("copied_files", `List (List.map (fun s -> `String s) sess.s_copied_files));
    ("finished", `Bool sess.s_finished);
    ("canceled", `Bool sess.s_canceled);
  ] @ deps_pair @ warnings_pair)

let compact_handoff ?artifact_sha256 ?graph_digest (sess : session) : string =
  let sha =
    match artifact_sha256 with
    | Some s when s <> "" -> s
    | _ -> sess.s_artifact_sha256 in
  let short_hex s =
    if s = "" then "-"
    else if String.length s > 12 then String.sub s 0 12
    else s in
  let kind_s = target_kind_to_string sess.s_target_kind in
  if not (is_open sess) then
    let term = if sess.s_finished then "finished" else "canceled" in
    Printf.sprintf "red-ink %s:%s [%s] sha=%s lgtms=%d\n"
      kind_s sess.s_target_slug term (short_hex sha) (List.length sess.s_lgtm_history)
  else
    let total = List.length sess.s_slices in
    let idx0 = Option.value (slice_index sess.s_slices sess.s_current_slice) ~default:0 in
    let cur_k = idx0 + 1 in
    let next_s = Option.value (next_slice_of sess) ~default:"(final)" in
    let remaining = List.filteri (fun i _ -> i > idx0) sess.s_slices in
    let clip_quote s =
      let clean = normalize_item s in
      if String.length clean <= 48 then clean
      else String.sub clean 0 45 ^ "..." in
    let total_lgtms = List.length sess.s_lgtm_history in
    let earlier = max 0 (total_lgtms - 5) in
    let recent = List.filteri (fun i _ -> i >= earlier) sess.s_lgtm_history in
    let settled_str =
      if recent = [] then "(none)"
      else
        let items =
          List.map (fun (r : lgtm_record) ->
              Printf.sprintf "%s=%S" r.lg_slice (clip_quote r.lg_quote)) recent in
        let prefix = if earlier > 0 then Printf.sprintf "(+%d earlier); " earlier else "" in
        prefix ^ String.concat "; " items in
    let rem_str = if remaining = [] then "(none)" else String.concat ", " remaining in
    let files_str = if sess.s_copied_files = [] then "(none)" else String.concat ", " sess.s_copied_files in
    let b = Buffer.create 384 in
    Printf.bprintf b "red-ink handoff: %s:%s (scope=%s, slice %d/%d)\n"
      kind_s sess.s_target_slug sess.s_scope cur_k total;
    Printf.bprintf b "current: %s | next: %s | breaker: %s (turns=%d, pivots=%d, backs=%d)\n"
      sess.s_current_slice next_s (breaker_state_to_string sess.s_breaker_state)
      sess.s_turns_in_slice sess.s_pivots_in_slice sess.s_back_count;
    Printf.bprintf b "artifact_sha256: %s\n" (if sha = "" then "-" else sha);
    (match graph_digest with
     | Some dg when dg <> "" -> Printf.bprintf b "graph_digest: %s\n" dg
     | _ -> ());
    Printf.bprintf b "settled (%d): %s\n" total_lgtms settled_str;
    Printf.bprintf b "remaining (%d): %s\n" (List.length remaining) rem_str;
    Printf.bprintf b "copied_files: %s\n" files_str;
    Printf.bprintf b "resume: bp3 red-ink status %s\n" sess.s_target_slug;
    Buffer.contents b

let render_status_table ?(warnings = []) (sess : session) =
  let rows = [
    [ "target"; Printf.sprintf "%s:%s" (target_kind_to_string sess.s_target_kind) sess.s_target_slug ];
    [ "scope"; sess.s_scope ];
    [ "current_slice"; sess.s_current_slice ];
    [ "turns_in_slice"; string_of_int sess.s_turns_in_slice ];
    [ "pivots_in_slice"; string_of_int sess.s_pivots_in_slice ];
    [ "back_count"; string_of_int sess.s_back_count ];
    [ "breaker_state"; breaker_state_to_string sess.s_breaker_state ];
    [ "action"; action_of_breaker sess.s_breaker_state ];
    [ "lgtm_count"; string_of_int (List.length sess.s_lgtm_history) ];
    [ "copied_files"; if sess.s_copied_files = [] then "-" else String.concat ", " sess.s_copied_files ];
    [ "state"; if sess.s_finished then "finished" else if sess.s_canceled then "canceled" else "active" ];
  ] in
  let tbl = Db.format_table [ "field"; "value" ] rows in
  if warnings = [] then tbl
  else
    let w_lines =
      List.map (fun w -> "warning: " ^ format_unrecorded_warning w) warnings
      |> String.concat "\n" in
    tbl ^ "\n" ^ w_lines ^ "\n"
