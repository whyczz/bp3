(* statusline — pure ANSI renderer, stdin/session parsers, horizontal width
   compaction, and JSON snapshot formatting for `bp3 harness statusline`.
   Zero filesystem, SQLite, or process I/O. *)

type palette = {
  rst : string;
  dim : string;
  cyn : string;
  grn : string;
  ylw : string;
  red : string;
  bld : string;
}

let palette_of ~no_color =
  if no_color then
    { rst = ""; dim = ""; cyn = ""; grn = ""; ylw = ""; red = ""; bld = "" }
  else
    {
      rst = "\027[0m";
      dim = "\027[2m";
      cyn = "\027[36m";
      grn = "\027[32m";
      ylw = "\027[33m";
      red = "\027[31m";
      bld = "\027[1m";
    }

type ctx_window = {
  used_pct : int option;
  window_size : int;
  used_tokens : int;
  total_tokens : int;
}

type stdin_payload = {
  cwd : string option;
  sid : string option;
  transcript_path : string option;
  ctx : ctx_window option;
  terminal_width : int option;
}

type session_record = {
  sr_target_kind : string;
  sr_quest : string option;
  sr_map : string option;
  sr_mode : string;
  sr_desk : string option;
  sr_red_ink_path : string option;
}

type node_focus = {
  nf_node : string;
  nf_state : string;
  nf_cycle : int;
}

type quest_summary = {
  qs_slug : string;
  qs_state : string;
  qs_total : int;
  qs_landed : int;
  qs_focus : node_focus option;
  qs_created_epoch : int option;
  qs_parent_map : string option;
}

type map_summary = {
  ms_slug : string;
  ms_status : string;
  ms_total : int;
  ms_done : int;
  ms_landed : int;
  ms_in_map : int;
  ms_blocked : int;
  ms_active : int;
  ms_to_merge : int;
  ms_ready : int;
  ms_waves_remaining : int;
}

type red_ink_target = {
  ri_kind : string;
  ri_slug : string;
  ri_slice : string option;
  ri_turns : int option;
  ri_breaker : string option;
}

type render_mode =
  | Non_bp3
  | Idle
  | Red_ink of red_ink_target
  | Map_live of map_summary
  | Map_fallback of string
  | Quest_live of quest_summary
  | Quest_fallback of { qf_slug : string; qf_parent_map : string option }

type render_input = {
  project_name : string;
  mode : render_mode;
  active_quest_count : int;
  ctx : ctx_window option;
  max_cols : int;
  now_epoch : int;
  no_color : bool;
}

(* ---------- UTF-8 column-width helpers ---------- *)

let utf8_len s =
  let n = String.length s in
  let rec loop i acc =
    if i >= n then acc
    else
      let b = Char.code s.[i] in
      let step =
        if b < 0x80 then 1
        else if b land 0xE0 = 0xC0 then 2
        else if b land 0xF0 = 0xE0 then 3
        else if b land 0xF8 = 0xF0 then 4
        else 1 in
      loop (i + step) (acc + 1) in
  loop 0 0

let utf8_take s count =
  let n = String.length s in
  let rec loop i taken =
    if i >= n || taken >= count then String.sub s 0 i
    else
      let b = Char.code s.[i] in
      let step =
        if b < 0x80 then 1
        else if b land 0xE0 = 0xC0 then 2
        else if b land 0xF0 = 0xE0 then 3
        else if b land 0xF8 = 0xF0 then 4
        else 1 in
      let next = min n (i + step) in
      loop next (taken + 1) in
  loop 0 0

let trunc_plain s max_c =
  if max_c <= 0 then ""
  else if utf8_len s <= max_c then s
  else if max_c = 1 then "…"
  else utf8_take s (max_c - 1) ^ "…"

(* ---------- pure formatting helpers ---------- *)

let fmt_tokens n =
  let n = max 0 n in
  if n >= 1_000_000 then
    let tenths = ((n * 10) + 500_000) / 1_000_000 in
    Printf.sprintf "%d.%dM" (tenths / 10) (tenths mod 10)
  else if n >= 1000 then
    Printf.sprintf "%dk" ((n + 500) / 1000)
  else
    string_of_int n

let fmt_bar ~done_n ~total ?(width = 8) () =
  let filled =
    if total > 0 then
      let raw = ((done_n * width) + (total / 2)) / total in
      max 0 (min width raw)
    else 0 in
  let empty = width - filled in
  let buf = Buffer.create (2 + (width * 3)) in
  Buffer.add_char buf '[';
  for _ = 1 to filled do Buffer.add_string buf "█" done;
  for _ = 1 to empty do Buffer.add_string buf "░" done;
  Buffer.add_char buf ']';
  Buffer.contents buf

let is_digit c = c >= '0' && c <= '9'

let strip_date_prefix s =
  if String.length s > 11
     && is_digit s.[0] && is_digit s.[1] && is_digit s.[2] && is_digit s.[3]
     && s.[4] = '-'
     && is_digit s.[5] && is_digit s.[6]
     && s.[7] = '-'
     && is_digit s.[8] && is_digit s.[9]
     && s.[10] = '-'
  then String.sub s 11 (String.length s - 11)
  else s

let compact_state_tag = function
  | "handed_off" -> "ho"
  | "blocked" -> "blk"
  | s -> s

let fmt_wall secs =
  let secs = max 0 secs in
  if secs < 60 then Printf.sprintf "%ds" secs
  else if secs < 3600 then Printf.sprintf "%dm" (secs / 60)
  else Printf.sprintf "%dh%02dm" (secs / 3600) ((secs mod 3600) / 60)

let parse_nonneg_int s =
  let s = String.trim s in
  if s = "" then None
  else
    let rec all_digits i =
      if i >= String.length s then true
      else is_digit s.[i] && all_digits (i + 1) in
    if all_digits 0 then int_of_string_opt s else None

let resolve_max_cols ?env_width ?json_width ?env_columns () =
  let (raw, explicit) =
    match env_width with
    | Some s -> (Option.value (parse_nonneg_int s) ~default:0, true)
    | None ->
        let jw = match json_width with Some w when w > 0 -> w | _ -> 0 in
        if jw > 0 then (jw, false)
        else
          let cw = match env_columns with
            | Some s -> Option.value (parse_nonneg_int s) ~default:0
            | None -> 0 in
          (cw, false) in
  if raw <= 0 then 0
  else if explicit then raw
  else if raw > 22 then raw - 2
  else raw

(* ---------- session ID & path validation ---------- *)

let valid_sid s =
  let n = String.length s in
  if n = 0 || n > 128 || s.[0] = '.' || Util.contains_sub s ".." then false
  else
    let ok c =
      (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
      || (c >= '0' && c <= '9') || c = '.' || c = '_' || c = '-' in
    let rec loop i = i >= n || (ok s.[i] && loop (i + 1)) in
    loop 0

let extract_sid_from_transcript p =
  let p = String.trim p in
  if p = "" then None
  else
    let marker = "/brain/" in
    let mlen = String.length marker in
    let plen = String.length p in
    let rec find_brain i =
      if i > plen - mlen then None
      else if String.sub p i mlen = marker then Some (i + mlen)
      else find_brain (i + 1) in
    match find_brain 0 with
    | Some start ->
        let tail = String.sub p start (plen - start) in
        let sid =
          match String.index_opt tail '/' with
          | Some idx -> String.sub tail 0 idx
          | None -> tail in
        if sid = "" then None else Some sid
    | None ->
        let base = Filename.basename p in
        if String.ends_with ~suffix:".jsonl" base then
          let stem = String.sub base 0 (String.length base - 6) in
          if stem = "" then None else Some stem
        else None

let safe_rel_path p =
  let n = String.length p in
  if n = 0 || p.[0] = '/' || String.contains p '\\' then false
  else
    let segs = String.split_on_char '/' p in
    not (List.exists (fun seg -> seg = "..") segs)

(* ---------- JSON parsers (fail-open via Json_decode) ---------- *)

let empty_payload = {
  cwd = None; sid = None; transcript_path = None; ctx = None; terminal_width = None;
}

let decode_opt dec j =
  match dec j with Ok v -> Some v | Error _ -> None

let non_empty_field name j =
  match Json_decode.assoc_opt name j with
  | Some v -> decode_opt (Json_decode.non_empty_string ~field:name) v
  | None -> None

let number_opt = function
  | Some (`Int i) -> Some (float_of_int i)
  | Some (`Float f) -> Some f
  | _ -> None

let floor_int f = int_of_float (floor f)

let parse_stdin_payload raw =
  let raw = String.trim raw in
  if raw = "" then empty_payload
  else
    match Yojson.Safe.from_string raw with
    | exception Yojson.Json_error _ -> empty_payload
    | `Assoc _ as j ->
        let cwd =
          let ws_dir =
            match Json_decode.assoc_opt "workspace" j with
            | Some (`Assoc _ as ws) -> non_empty_field "current_dir" ws
            | _ -> None in
          match ws_dir with
          | Some _ as d -> d
          | None -> non_empty_field "cwd" j in
        let sid =
          List.find_map (fun k -> non_empty_field k j)
            [ "session_id"; "conversation_id"; "conversationId" ] in
        let transcript_path = non_empty_field "transcript_path" j in
        let ctx =
          match Json_decode.assoc_opt "context_window" j with
          | Some (`Assoc _ as cw) ->
              let pct_f = number_opt (Json_decode.assoc_opt "used_percentage" cw) in
              let size =
                match number_opt (Json_decode.assoc_opt "context_window_size" cw) with
                | Some f -> max 0 (floor_int f)
                | None -> 0 in
              let in_tok =
                match number_opt (Json_decode.assoc_opt "total_input_tokens" cw) with
                | Some f -> max 0 (floor_int f)
                | None -> 0 in
              let out_tok =
                match number_opt (Json_decode.assoc_opt "total_output_tokens" cw) with
                | Some f -> max 0 (floor_int f)
                | None -> 0 in
              (match pct_f with
               | None -> None
               | Some pf ->
                   let used_pct = floor_int (pf +. 0.5) in
                   let used_tokens =
                     if size > 0 then
                       floor_int ((float_of_int size *. pf /. 100.0) +. 0.5)
                     else 0 in
                   Some {
                     used_pct = Some used_pct;
                     window_size = size;
                     used_tokens;
                     total_tokens = in_tok + out_tok;
                   })
          | _ -> None in
        let terminal_width =
          let term_w =
            match Json_decode.assoc_opt "terminal" j with
            | Some (`Assoc _ as t) -> number_opt (Json_decode.assoc_opt "width" t)
            | _ -> None in
          let w_opt =
            List.find_map Fun.id [
              number_opt (Json_decode.assoc_opt "terminal_width" j);
              term_w;
              number_opt (Json_decode.assoc_opt "columns" j);
              number_opt (Json_decode.assoc_opt "width" j);
            ] in
          match w_opt with
          | Some f when floor_int f > 0 -> Some (floor_int f)
          | _ -> None in
        { cwd; sid; transcript_path; ctx; terminal_width }
    | _ -> empty_payload

let session_record_decoder : session_record Json_decode.t =
  let open Json_decode in
  let opt_non_empty name =
    fun j -> Ok (non_empty_field name j) in
  object_ ~scope:"session_to_statusline"
    (let+ sr_target_kind = map (Option.value ~default:"") (opt_non_empty "target_kind")
     and+ sr_quest = opt_non_empty "quest"
     and+ sr_map = opt_non_empty "map"
     and+ sr_mode = map (Option.value ~default:"") (opt_non_empty "mode")
     and+ sr_desk = opt_non_empty "desk"
     and+ sr_red_ink_path = opt_non_empty "red_ink_path" in
     { sr_target_kind; sr_quest; sr_map; sr_mode; sr_desk; sr_red_ink_path })

let parse_session_record raw =
  match Yojson.Safe.from_string raw with
  | exception Yojson.Json_error _ -> None
  | j -> decode_opt session_record_decoder j

(* ---------- ANSI rendering (exact parity with scripts/agy-statusline) ---------- *)

type rendered_ctx = {
  ctx_plain : string;
  ctx_ansi : string;
  ctx_short_plain : string;
  ctx_short_ansi : string;
}

let render_ctx (p : palette) = function
  | None -> None
  | Some cw ->
      (match cw.used_pct with
       | Some pct when pct >= 0 ->
           let color =
             if pct >= 85 then p.red
             else if pct >= 60 then p.ylw
             else p.grn in
           let plain =
             if cw.window_size > 0 then
               Printf.sprintf "ctx %s/%s (%d%%)"
                 (fmt_tokens cw.used_tokens) (fmt_tokens cw.window_size) pct
             else
               Printf.sprintf "ctx %s (%d%%)" (fmt_tokens cw.total_tokens) pct in
           let short_plain = Printf.sprintf "ctx %d%%" pct in
           Some {
             ctx_plain = plain;
             ctx_ansi = color ^ plain ^ p.rst;
             ctx_short_plain = short_plain;
             ctx_short_ansi = color ^ short_plain ^ p.rst;
           }
       | _ -> None)

let render_idle ~pfx ~pfx_sp ~max_cols ~p ~ctx_opt =
  let idle_plain = pfx_sp ^ "idle" in
  let idle_len = utf8_len idle_plain in
  match ctx_opt with
  | Some c ->
      let full_p = idle_plain ^ " | " ^ c.ctx_plain in
      if max_cols <= 0 || utf8_len full_p <= max_cols then
        Printf.sprintf "%s%s%s idle %s|%s %s" p.cyn pfx p.rst p.dim p.rst c.ctx_ansi
      else
        let short_p = idle_plain ^ " | " ^ c.ctx_short_plain in
        if utf8_len short_p <= max_cols then
          Printf.sprintf "%s%s%s idle %s|%s %s" p.cyn pfx p.rst p.dim p.rst c.ctx_short_ansi
        else if max_cols >= idle_len then
          Printf.sprintf "%s%s%s idle" p.cyn pfx p.rst
        else
          trunc_plain idle_plain max_cols
  | None ->
      if max_cols <= 0 || max_cols >= idle_len then
        Printf.sprintf "%s%s%s idle" p.cyn pfx p.rst
      else
        trunc_plain idle_plain max_cols

let render_red_ink ~pfx ~pfx_sp ~max_cols ~p ~warn_plain ~warn_ansi ~ctx_opt (ri : red_ink_target) =
  let pfx_sp_len = utf8_len pfx_sp in
  let badge_plain =
    match ri.ri_slice, ri.ri_turns, ri.ri_breaker with
    | Some sl, Some t, Some br when br = "pause_and_reflect" ->
        Printf.sprintf "[red-ink %s t%d PAUSE]" sl t
    | Some sl, Some t, _ when t > 0 ->
        Printf.sprintf "[red-ink %s t%d]" sl t
    | _ -> "[red-ink]" in
  let badge_color =
    match ri.ri_breaker with
    | Some "pause_and_reflect" -> p.red
    | _ -> p.ylw in
  let ri_label = if ri.ri_kind = "map" then "map:" ^ ri.ri_slug else ri.ri_slug in
  let ri_warn_p = if warn_plain = "" then "" else " | " ^ warn_plain in
  let ri_ctx_p, ri_ctx_s =
    match ctx_opt with
    | Some c -> (" | " ^ c.ctx_plain, Printf.sprintf " %s|%s %s" p.dim p.rst c.ctx_ansi)
    | None -> ("", "") in
  let full_p = Printf.sprintf "%s%s %s%s%s" pfx_sp ri_label badge_plain ri_warn_p ri_ctx_p in
  if max_cols <= 0 || utf8_len full_p <= max_cols then
    Printf.sprintf "%s%s%s%s %s %s%s%s%s%s"
      p.bld p.cyn pfx p.rst ri_label badge_color badge_plain p.rst warn_ansi ri_ctx_s
  else
    let ri_short =
      if ri.ri_kind = "map" then "map:" ^ strip_date_prefix ri.ri_slug
      else strip_date_prefix ri.ri_slug in
    let compact_badge = "[red-ink]" in
    let (use_ctx_p, use_ctx_s) =
      let cand = Printf.sprintf "%s%s %s%s%s" pfx_sp ri_short compact_badge ri_warn_p ri_ctx_p in
      if utf8_len cand > max_cols then
        match ctx_opt with
        | Some c -> (" | " ^ c.ctx_short_plain, Printf.sprintf " %s|%s %s" p.dim p.rst c.ctx_short_ansi)
        | None -> (ri_ctx_p, ri_ctx_s)
      else (ri_ctx_p, ri_ctx_s) in
    let cand = Printf.sprintf "%s%s %s%s%s" pfx_sp ri_short compact_badge ri_warn_p use_ctx_p in
    if utf8_len cand <= max_cols then
      Printf.sprintf "%s%s%s%s %s %s%s%s%s%s"
        p.bld p.cyn pfx p.rst ri_short badge_color compact_badge p.rst warn_ansi use_ctx_s
    else
      let badge_overhead = 1 + utf8_len compact_badge in
      let (uwp, uws, ucp, ucs) =
        let avail0 = max_cols - (pfx_sp_len + badge_overhead + utf8_len ri_warn_p + utf8_len use_ctx_p) in
        let (wp, ws) = if avail0 < 6 && ri_warn_p <> "" then ("", "") else (ri_warn_p, warn_ansi) in
        let avail1 = max_cols - (pfx_sp_len + badge_overhead + utf8_len wp + utf8_len use_ctx_p) in
        let (cp, cs) = if avail1 < 6 && use_ctx_p <> "" then ("", "") else (use_ctx_p, use_ctx_s) in
        (wp, ws, cp, cs) in
      let avail = max_cols - (pfx_sp_len + badge_overhead + utf8_len uwp + utf8_len ucp) in
      if avail >= 2 then
        Printf.sprintf "%s%s%s%s %s %s%s%s%s%s"
          p.bld p.cyn pfx p.rst (trunc_plain ri_short avail) badge_color compact_badge p.rst uws ucs
      else
        trunc_plain (Printf.sprintf "%s%s %s" pfx_sp ri_short compact_badge) max_cols

let render_map_fallback ~pfx ~pfx_sp ~max_cols ~p ~ctx_opt slug =
  let pfx_sp_len = utf8_len pfx_sp in
  let lbl = "map:" ^ slug in
  let (cp, cs) =
    match ctx_opt with
    | Some c -> (" | " ^ c.ctx_plain, Printf.sprintf " %s|%s %s" p.dim p.rst c.ctx_ansi)
    | None -> ("", "") in
  let full = pfx_sp ^ lbl ^ cp in
  if max_cols <= 0 || utf8_len full <= max_cols then
    Printf.sprintf "%s%s%s %s%s" p.cyn pfx p.rst lbl cs
  else
    let short_lbl = "map:" ^ strip_date_prefix slug in
    let (cp, cs) =
      match ctx_opt with
      | Some c -> (" | " ^ c.ctx_short_plain, Printf.sprintf " %s|%s %s" p.dim p.rst c.ctx_short_ansi)
      | None -> ("", "") in
    let avail = max_cols - pfx_sp_len - utf8_len cp in
    let (cs, avail) =
      if avail < 6 && cp <> "" then ("", max_cols - pfx_sp_len)
      else (cs, avail) in
    if avail >= 2 then
      Printf.sprintf "%s%s%s %s%s" p.cyn pfx p.rst (trunc_plain short_lbl avail) cs
    else
      trunc_plain (pfx_sp ^ short_lbl) max_cols

let render_map_live ~pfx ~pfx_sp ~max_cols ~p ~ctx_opt (m : map_summary) =
  let pfx_sp_len = utf8_len pfx_sp in
  let pct = if m.ms_total > 0 then (m.ms_done * 100) / m.ms_total else 0 in
  let bar = fmt_bar ~done_n:m.ms_done ~total:m.ms_total () in
  let (detail_plain, detail_ansi) =
    if m.ms_total > 0 && m.ms_done = m.ms_total && m.ms_in_map > 0 then
      let s = Printf.sprintf "%d in-map (release ready)" m.ms_in_map in
      (s, p.grn ^ s ^ p.rst)
    else if m.ms_total > 0 && m.ms_landed = m.ms_total then
      ("landed", p.grn ^ "landed" ^ p.rst)
    else
      let bits =
        (if m.ms_blocked > 0 then [ (Printf.sprintf "%d blocked" m.ms_blocked, Printf.sprintf "%s%d blocked%s" p.red m.ms_blocked p.rst) ] else [])
        @ (if m.ms_active > 0 then [ (Printf.sprintf "%d active" m.ms_active, Printf.sprintf "%s%d active%s" p.ylw m.ms_active p.rst) ] else [])
        @ (if m.ms_to_merge > 0 then [ (Printf.sprintf "%d to-merge" m.ms_to_merge, Printf.sprintf "%s%d to-merge%s" p.cyn m.ms_to_merge p.rst) ] else [])
        @ (if m.ms_in_map > 0 then [ (Printf.sprintf "%d in-map" m.ms_in_map, Printf.sprintf "%s%d in-map%s" p.grn m.ms_in_map p.rst) ] else []) in
      let bits =
        if bits = [] && m.ms_ready > 0 then
          [ (Printf.sprintf "%d ready" m.ms_ready, Printf.sprintf "%s%d ready%s" p.cyn m.ms_ready p.rst) ]
        else bits in
      match bits with
      | [] -> ("idle", p.dim ^ "idle" ^ p.rst)
      | _ ->
          let jp = String.concat ", " (List.map fst bits) in
          let ja = String.concat ", " (List.map snd bits) in
          if m.ms_waves_remaining > 0 then ("W1: " ^ jp, "W1: " ^ ja)
          else (jp, ja) in
  let (cp, cs) =
    match ctx_opt with
    | Some c -> (" | " ^ c.ctx_plain, Printf.sprintf " %s|%s %s" p.dim p.rst c.ctx_ansi)
    | None -> ("", "") in
  let frac = Printf.sprintf "%d/%d" m.ms_done m.ms_total in
  let full_p = Printf.sprintf "%smap:%s %s %s (%d%%) | %s%s"
    pfx_sp m.ms_slug bar frac pct detail_plain cp in
  if max_cols <= 0 || utf8_len full_p <= max_cols then
    Printf.sprintf "%s%s%s%s map:%s %s%s%s %s (%d%%) %s|%s %s%s"
      p.bld p.cyn pfx p.rst m.ms_slug p.grn bar p.rst frac pct p.dim p.rst detail_ansi cs
  else
    let short_slug = strip_date_prefix m.ms_slug in
    let (mcp, mcs) =
      match ctx_opt with
      | Some c -> (" | " ^ c.ctx_short_plain, Printf.sprintf " %s|%s %s" p.dim p.rst c.ctx_short_ansi)
      | None -> ("", "") in
    (* Tier 1 *)
    let cand1 = Printf.sprintf "%smap:%s %s %s (%d%%) | %s%s"
      pfx_sp short_slug bar frac pct detail_plain cp in
    if utf8_len cand1 <= max_cols then
      Printf.sprintf "%s%s%s%s map:%s %s%s%s %s (%d%%) %s|%s %s%s"
        p.bld p.cyn pfx p.rst short_slug p.grn bar p.rst frac pct p.dim p.rst detail_ansi cs
    else
      (* Tier 2: drop bar -> numbers + detail + compact ctx *)
      let fixed2 = pfx_sp_len + 4 + 1 + String.length frac + 3 + utf8_len detail_plain + utf8_len mcp in
      let avail2 = max_cols - fixed2 in
      if avail2 >= 8 then
        Printf.sprintf "%s%s%s%s map:%s %s%s%s %s|%s %s%s"
          p.bld p.cyn pfx p.rst (trunc_plain short_slug avail2) p.grn frac p.rst p.dim p.rst detail_ansi mcs
      else
        (* Tier 3: drop detail *)
        let fixed3 = pfx_sp_len + 4 + 1 + String.length frac + utf8_len mcp in
        let avail3 = max_cols - fixed3 in
        if avail3 >= 4 then
          Printf.sprintf "%s%s%s%s map:%s %s%s%s%s"
            p.bld p.cyn pfx p.rst (trunc_plain short_slug avail3) p.grn frac p.rst mcs
        else
          trunc_plain (Printf.sprintf "%smap:%s %s" pfx_sp short_slug frac) max_cols

let render_quest_fallback ~pfx ~pfx_sp ~max_cols ~p ~warn_plain ~warn_ansi ~ctx_opt ~slug ~parent_map =
  let pfx_sp_len = utf8_len pfx_sp in
  let q_label = match parent_map with Some m -> Printf.sprintf "map:%s > %s" m slug | None -> slug in
  let wp = if warn_plain = "" then "" else " | " ^ warn_plain in
  let (cp, cs) =
    match ctx_opt with
    | Some c -> (" | " ^ c.ctx_plain, Printf.sprintf " %s|%s %s" p.dim p.rst c.ctx_ansi)
    | None -> ("", "") in
  let full = pfx_sp ^ q_label ^ wp ^ cp in
  if max_cols <= 0 || utf8_len full <= max_cols then
    Printf.sprintf "%s%s%s %s%s%s" p.cyn pfx p.rst q_label warn_ansi cs
  else
    let q_short = strip_date_prefix slug in
    let (cp, cs) =
      match ctx_opt with
      | Some c -> (" | " ^ c.ctx_short_plain, Printf.sprintf " %s|%s %s" p.dim p.rst c.ctx_short_ansi)
      | None -> ("", "") in
    let avail = max_cols - pfx_sp_len - utf8_len cp in
    let (cs, avail) = if avail < 6 && cp <> "" then ("", max_cols - pfx_sp_len) else (cs, avail) in
    if avail >= 2 then
      Printf.sprintf "%s%s%s %s%s" p.cyn pfx p.rst (trunc_plain q_short avail) cs
    else
      trunc_plain (pfx_sp ^ q_short) max_cols

let render_quest_live ~pfx ~pfx_sp ~max_cols ~now_epoch ~p ~warn_plain ~warn_ansi ~ctx_opt (q : quest_summary) =
  let pfx_sp_len = utf8_len pfx_sp in
  let pct = if q.qs_total > 0 then (q.qs_landed * 100) / q.qs_total else 0 in
  let bar = fmt_bar ~done_n:q.qs_landed ~total:q.qs_total () in
  let short_node_opt =
    match q.qs_focus with
    | None -> None
    | Some nf ->
        let sn =
          if String.starts_with ~prefix:"node-" nf.nf_node then
            String.sub nf.nf_node 5 (String.length nf.nf_node - 5)
          else nf.nf_node in
        if sn = "" then None else Some (sn, nf.nf_state, nf.nf_cycle) in
  let (node_color, node_plain) =
    match short_node_opt with
    | Some (sn, st, cyc) ->
        let c =
          if st = "blocked" then p.red
          else if st = "handed_off" then p.ylw
          else p.cyn in
        (c, Printf.sprintf "%s (%s c%d)" sn st cyc)
    | None ->
        if q.qs_total > 0 && q.qs_landed = q.qs_total then (p.grn, "finished (goal_fin)")
        else (p.dim, "idle") in
  let node_part = node_color ^ node_plain ^ p.rst in
  let (wall_plain, wall_part) =
    match q.qs_created_epoch with
    | Some cep when cep >= 0 && now_epoch >= cep ->
        let w = fmt_wall (now_epoch - cep) in
        (" | " ^ w, Printf.sprintf " %s|%s %s" p.dim p.rst w)
    | _ -> ("", "") in
  let warn_p = if warn_plain = "" then "" else " | " ^ warn_plain in
  let (ctx_p, ctx_s) =
    match ctx_opt with
    | Some c -> (" | " ^ c.ctx_plain, Printf.sprintf " %s|%s %s" p.dim p.rst c.ctx_ansi)
    | None -> ("", "") in
  let q_label =
    match q.qs_parent_map with
    | Some m -> Printf.sprintf "map:%s > %s" m q.qs_slug
    | None -> q.qs_slug in
  let frac = Printf.sprintf "%d/%d" q.qs_landed q.qs_total in
  (* Tier 0 *)
  let full_p = Printf.sprintf "%s%s %s %s (%d%%) | %s%s%s%s"
    pfx_sp q_label bar frac pct node_plain wall_plain warn_p ctx_p in
  if max_cols <= 0 || utf8_len full_p <= max_cols then
    Printf.sprintf "%s%s%s%s %s %s%s%s %s (%d%%) %s|%s %s%s%s%s"
      p.bld p.cyn pfx p.rst q_label p.grn bar p.rst frac pct p.dim p.rst node_part wall_part warn_ansi ctx_s
  else
    let q_nodate = strip_date_prefix q.qs_slug in
    let q_short =
      match q.qs_parent_map with
      | Some m -> Printf.sprintf "map:%s > %s" (strip_date_prefix m) q_nodate
      | None -> q_nodate in
    (* Tier 1 *)
    let cand1 = Printf.sprintf "%s%s %s %s (%d%%) | %s%s%s%s"
      pfx_sp q_short bar frac pct node_plain wall_plain warn_p ctx_p in
    if utf8_len cand1 <= max_cols then
      Printf.sprintf "%s%s%s%s %s %s%s%s %s (%d%%) %s|%s %s%s%s%s"
        p.bld p.cyn pfx p.rst q_short p.grn bar p.rst frac pct p.dim p.rst node_part wall_part warn_ansi ctx_s
    else
      let cand1b = Printf.sprintf "%s%s %s %s (%d%%) | %s%s%s"
        pfx_sp q_short bar frac pct node_plain warn_p ctx_p in
      if utf8_len cand1b <= max_cols then
        Printf.sprintf "%s%s%s%s %s %s%s%s %s (%d%%) %s|%s %s%s%s"
          p.bld p.cyn pfx p.rst q_short p.grn bar p.rst frac pct p.dim p.rst node_part warn_ansi ctx_s
      else
        let q_slug = q_nodate in
        let (q_ctx_p, q_ctx_s) =
          match ctx_opt with
          | Some c -> (" | " ^ c.ctx_short_plain, Printf.sprintf " %s|%s %s" p.dim p.rst c.ctx_short_ansi)
          | None -> ("", "") in
        let fit_node_text budget =
          match short_node_opt with
          | Some (sn, st, cyc) ->
              let suf = Printf.sprintf " (%s c%d)" (compact_state_tag st) cyc in
              let name_budget = budget - String.length suf in
              if name_budget < 6 then None
              else Some (trunc_plain sn name_budget ^ suf)
          | None ->
              if q.qs_total > 0 && q.qs_landed = q.qs_total then
                if budget >= 19 then Some "finished (goal_fin)"
                else if budget >= 8 then Some "goal_fin"
                else None
              else if budget >= 4 then Some "idle"
              else None in
        (* Tier 2: drop bar -> numbers + node + compact ctx *)
        let fixed_with_node = pfx_sp_len + 1 + String.length frac + 3 + utf8_len q_ctx_p in
        let avail2 = max_cols - fixed_with_node in
        let tier2_opt =
          if avail2 < 20 then None
          else
            let slug_cap = min (utf8_len q_slug) (max 10 (avail2 / 2)) in
            let node_cap = avail2 - slug_cap in
            match fit_node_text node_cap with
            | None -> None
            | Some fitted_node ->
                let fn_len = utf8_len fitted_node in
                let slug_cap = if fn_len < node_cap then avail2 - fn_len else slug_cap in
                let fitted_slug = trunc_plain q_slug slug_cap in
                Some (Printf.sprintf "%s%s%s%s %s %s%s%s %s|%s %s%s%s%s"
                  p.bld p.cyn pfx p.rst fitted_slug p.grn frac p.rst p.dim p.rst node_color fitted_node p.rst q_ctx_s) in
        match tier2_opt with
        | Some line -> line
        | None ->
            (* Tier 3: drop node, keep truncated slug + numbers + compact ctx *)
            let fixed3 = pfx_sp_len + 1 + String.length frac + utf8_len q_ctx_p in
            let avail3 = max_cols - fixed3 in
            if avail3 >= 4 then
              Printf.sprintf "%s%s%s%s %s %s%s%s%s"
                p.bld p.cyn pfx p.rst (trunc_plain q_slug avail3) p.grn frac p.rst q_ctx_s
            else
              (* Tier 4: ultra-narrow — drop ctx *)
              let fixed4 = pfx_sp_len + 1 + String.length frac in
              let avail4 = max_cols - fixed4 in
              if avail4 >= 2 then
                Printf.sprintf "%s%s%s%s %s %s%s%s"
                  p.bld p.cyn pfx p.rst (trunc_plain q_slug avail4) p.grn frac p.rst
              else
                trunc_plain (Printf.sprintf "%s%s %s" pfx_sp q_slug frac) max_cols

let render_ansi (inp : render_input) =
  let p = palette_of ~no_color:inp.no_color in
  let ctx_opt = render_ctx p inp.ctx in
  let bp3_env () =
    let pfx = if inp.project_name = "" then "bp3:" else Printf.sprintf "bp3(%s):" inp.project_name in
    let pfx_sp = pfx ^ " " in
    let (warn_plain, warn_ansi) =
      if inp.active_quest_count > 1 then
        let wp = Printf.sprintf "WARN: %d active quests" inp.active_quest_count in
        (wp, Printf.sprintf " %s|%s %s%s%s" p.dim p.rst p.red wp p.rst)
      else ("", "") in
    (pfx, pfx_sp, warn_plain, warn_ansi) in
  match inp.mode with
  | Non_bp3 ->
      (match ctx_opt with Some c -> c.ctx_ansi | None -> "")
  | Idle ->
      let (pfx, pfx_sp, _, _) = bp3_env () in
      render_idle ~pfx ~pfx_sp ~max_cols:inp.max_cols ~p ~ctx_opt
  | Red_ink ri ->
      let (pfx, pfx_sp, warn_plain, warn_ansi) = bp3_env () in
      render_red_ink ~pfx ~pfx_sp ~max_cols:inp.max_cols ~p ~warn_plain ~warn_ansi ~ctx_opt ri
  | Map_fallback slug ->
      let (pfx, pfx_sp, _, _) = bp3_env () in
      render_map_fallback ~pfx ~pfx_sp ~max_cols:inp.max_cols ~p ~ctx_opt slug
  | Map_live ms ->
      let (pfx, pfx_sp, _, _) = bp3_env () in
      render_map_live ~pfx ~pfx_sp ~max_cols:inp.max_cols ~p ~ctx_opt ms
  | Quest_fallback { qf_slug; qf_parent_map } ->
      let (pfx, pfx_sp, warn_plain, warn_ansi) = bp3_env () in
      render_quest_fallback ~pfx ~pfx_sp ~max_cols:inp.max_cols ~p ~warn_plain ~warn_ansi ~ctx_opt ~slug:qf_slug ~parent_map:qf_parent_map
  | Quest_live qs ->
      let (pfx, pfx_sp, warn_plain, warn_ansi) = bp3_env () in
      render_quest_live ~pfx ~pfx_sp ~max_cols:inp.max_cols ~now_epoch:inp.now_epoch ~p ~warn_plain ~warn_ansi ~ctx_opt qs

(* ---------- JSON snapshot serializer (Pi single-call contract) ---------- *)

let opt_str_json = function Some s -> `String s | None -> `Null

let snapshot_json ~ok ~repo_root ~repo_name ~has_backpack ~desks ~quest ~map ~red_ink =
  `Assoc [
    ("ok", `Bool ok);
    ("repo_root", opt_str_json repo_root);
    ("repo_name", opt_str_json repo_name);
    ("has_backpack", `Bool has_backpack);
    ("desks", `List desks);
    ("quest", Option.value quest ~default:`Null);
    ("map", Option.value map ~default:`Null);
    ("red_ink", Option.value red_ink ~default:`Null);
  ]
