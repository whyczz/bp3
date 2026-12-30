(* log — pure domain model, git plumbing parsers, quest<->release & commit->quest
   linker, author-date windowing, deterministic ordering, and JSON/table renderers
   for `bp3 log`. Zero I/O, zero mutable globals, zero esc3 coupling. *)

type event_kind =
  | Release
  | Commit
  | Quest
  | Red_ink
  | Map
  | Deploy
  | Ticket

let all_kinds = [ Release; Commit; Quest; Red_ink; Map; Deploy; Ticket ]

let milestone_kinds = [ Release; Quest; Red_ink; Map; Deploy; Ticket ]

let kind_to_string = function
  | Release -> "release"
  | Commit -> "commit"
  | Quest -> "quest"
  | Red_ink -> "red_ink"
  | Map -> "map"
  | Deploy -> "deploy"
  | Ticket -> "ticket"

let kind_of_string = function
  | "release" -> Some Release
  | "commit" -> Some Commit
  | "quest" -> Some Quest
  | "red_ink" -> Some Red_ink
  | "map" -> Some Map
  | "deploy" -> Some Deploy
  | "ticket" -> Some Ticket
  | _ -> None

let kind_rank = function
  | Release -> 0
  | Quest -> 1
  | Red_ink -> 2
  | Map -> 3
  | Deploy -> 4
  | Ticket -> 5
  | Commit -> 6

type branch_scope =
  | All_local
  | Default_only

let branch_scope_to_string = function
  | All_local -> "all"
  | Default_only -> "default"

let branch_scope_of_string = function
  | "all" -> Some All_local
  | "default" -> Some Default_only
  | _ -> None

(* Explicit fail-closed author filter: Unfiltered matches all commits;
   Match [] matches ZERO commits (e.g. --mine when git config is unset). *)
type author_filter =
  | Unfiltered
  | Match of string list

type window = {
  from_s : int;
  to_s : int;
  from_iso : string;
  to_iso : string;
}

type query = {
  window : window;
  repos : string list;
  kinds : event_kind list;
  milestones : bool;
  branches : branch_scope;
  mine : bool;
  authors : string list;
  limit : int option;
  fmt : string;
}

type repo_scan = {
  rs_name : string;
  rs_root : string;
  rs_mode : string;
  rs_scanned : bool;
  rs_author_filter : string list;
}

type warning = {
  w_code : string;
  w_repo : string option;
  w_root : string option;
  w_detail : string;
}

type event = {
  ev_id : string;
  ev_ts : string;
  ev_ts_s : int;
  ev_repo : string;
  ev_kind : event_kind;
  ev_ref : string;
  ev_title : string;
  ev_meta : (string * Yojson.Safe.t) list;
}

type raw_tag = {
  rt_tag : string;
  rt_ts_s : int;
  rt_sha : string;
  rt_subject : string;
  rt_approver : string option;
}

type raw_commit = {
  rc_sha : string;
  rc_author_ts_s : int;
  rc_commit_ts_s : int;
  rc_author_email : string;
  rc_author_name : string;
  rc_subject : string;
  rc_refs : string;
  rc_files : int;
  rc_ins : int;
  rc_dels : int;
  rc_binary : int;
}

type raw_scoped = {
  rq_slug : string;
  rq_ts_s : int;
  rq_commit_sha : string;
  rq_title : string option;
  rq_status : string option;
}

type repo_git_data = {
  rg_repo : string;
  rg_author_filter : author_filter;
  rg_tags : raw_tag list;
  rg_scoped : raw_scoped list;
  rg_commits : raw_commit list;
}

type report = {
  rep_window : window;
  rep_repos : repo_scan list;
  rep_events : event list;
  rep_truncated : bool;
  rep_warnings : warning list;
}

(* ---------- Window & duration math ---------- *)

let default_last_s = 7 * 86400
let max_days = 365
let max_hours = 8760

let parse_duration_s raw : (int, string) result =
  let s = String.trim raw in
  let len = String.length s in
  if len < 2 then Error (Printf.sprintf "invalid duration %S (expected <N>d or <N>h)" raw)
  else
    let unit_c = s.[len - 1] in
    let num_s = String.sub s 0 (len - 1) in
    let all_digits =
      String.length num_s > 0
      && String.for_all (fun c -> c >= '0' && c <= '9') num_s in
    if not all_digits then
      Error (Printf.sprintf "invalid duration %S (expected positive integer + d|h)" raw)
    else
      match int_of_string_opt num_s with
      | None -> Error (Printf.sprintf "duration out of range: %S" raw)
      | Some n when n <= 0 ->
          Error (Printf.sprintf "duration must be positive: %S" raw)
      | Some n -> (
          match unit_c with
          | 'd' ->
              if n > max_days then
                Error (Printf.sprintf "duration %S exceeds maximum %dd" raw max_days)
              else Ok (n * 86400)
          | 'h' ->
              if n > max_hours then
                Error (Printf.sprintf "duration %S exceeds maximum %dh" raw max_hours)
              else Ok (n * 3600)
          | _ ->
              Error (Printf.sprintf "invalid duration unit in %S (expected d or h)" raw))

let make_window ~from_s ~to_s : (window, string) result =
  if from_s > to_s then
    Error
      (Printf.sprintf "invalid window: --from (%s) is after --to (%s)"
         (Db.format_utc_iso from_s) (Db.format_utc_iso to_s))
  else
    Ok
      {
        from_s;
        to_s;
        from_iso = Db.format_utc_iso from_s;
        to_iso = Db.format_utc_iso to_s;
      }

let resolve_window ~now_s ~last ~from_raw ~to_raw : (window, string) result =
  match (last, from_raw, to_raw) with
  | Some _, Some _, _ | Some _, _, Some _ ->
      Error "--last cannot be combined with --from or --to"
  | None, None, Some _ ->
      Error "--to requires --from"
  | Some dur_raw, None, None ->
      Result.bind (parse_duration_s dur_raw) (fun dur_s ->
          make_window ~from_s:(now_s - dur_s) ~to_s:now_s)
  | None, None, None ->
      make_window ~from_s:(now_s - default_last_s) ~to_s:now_s
  | None, Some f_raw, t_opt -> (
      match Util.epoch_int_of_iso_or_date ~end_of_day:false (String.trim f_raw) with
      | None ->
          Error (Printf.sprintf "invalid --from timestamp/date: %S (expected YYYY-MM-DD or RFC3339)" f_raw)
      | Some from_s -> (
          match t_opt with
          | None -> make_window ~from_s ~to_s:now_s
          | Some t_raw -> (
              match Util.epoch_int_of_iso_or_date ~end_of_day:true (String.trim t_raw) with
              | None ->
                  Error (Printf.sprintf "invalid --to timestamp/date: %S (expected YYYY-MM-DD or RFC3339)" t_raw)
              | Some to_s -> make_window ~from_s ~to_s)))

(* ---------- Effective kind selection & author matching ---------- *)

let effective_kinds (q : query) : event_kind list =
  if q.milestones then milestone_kinds
  else if q.kinds = [] then all_kinds
  else q.kinds

let wants_kind (q : query) (k : event_kind) : bool =
  List.mem k (effective_kinds q)

let normalize_id s = String.lowercase_ascii (String.trim s)

let match_author (af : author_filter) ~email ~name : bool =
  match af with
  | Unfiltered -> true
  | Match [] -> false
  | Match ids ->
      let e = normalize_id email in
      let n = normalize_id name in
      List.exists
        (fun raw ->
          let target = normalize_id raw in
          target <> "" && (e = target || n = target))
        ids

(* ---------- Tag subject heading cleanup ---------- *)

let strip_leading_sep s =
  let s = String.trim s in
  let prefixes = [ "\xe2\x80\x94"; "\xe2\x80\x93"; "--"; "-"; ":" ] in
  match List.find_map (fun prefix -> Util.strip_prefix ~prefix s) prefixes with
  | Some rest -> String.trim rest
  | None -> s

let has_tag_boundary rest =
  rest = ""
  || rest.[0] = ' ' || rest.[0] = '\t'
  || List.exists
       (fun prefix -> Option.is_some (Util.strip_prefix ~prefix rest))
       [ "\xe2\x80\x94"; "\xe2\x80\x93"; "--"; ":" ]

let strip_tag_heading ~tag subject =
  let s = String.trim subject in
  if s = "" then tag
  else
    let s =
      match Util.strip_prefix ~prefix:"#" s with
      | Some rest -> String.trim rest
      | None -> s in
    let cleaned =
      match Util.strip_prefix ~prefix:tag s with
      | Some rest when has_tag_boundary rest -> strip_leading_sep rest
      | _ -> s in
    if cleaned = "" then tag else cleaned

(* ---------- Pure NUL/RS git plumbing parsers ---------- *)

let split_nonempty_lines s =
  String.split_on_char '\n' s
  |> List.map (fun l ->
         let n = String.length l in
         if n > 0 && l.[n - 1] = '\r' then String.sub l 0 (n - 1) else l)
  |> List.filter (fun l -> l <> "")

let parse_tag_record record : raw_tag option =
  match String.split_on_char '\x00' record with
  | tag :: ts_raw :: sha :: subj :: body_parts -> (
      let body = String.concat "\x00" body_parts in
      match int_of_string_opt (String.trim ts_raw) with
      | Some rt_ts_s when String.trim tag <> "" ->
          Some
            {
              rt_tag = String.trim tag;
              rt_ts_s;
              rt_sha = String.trim sha;
              rt_subject = String.trim subj;
              rt_approver = Release.parse_approver_trailer body;
            }
      | _ -> None)
  | tag :: ts_raw :: sha :: [] -> (
      match int_of_string_opt (String.trim ts_raw) with
      | Some rt_ts_s when String.trim tag <> "" ->
          Some
            {
              rt_tag = String.trim tag;
              rt_ts_s;
              rt_sha = String.trim sha;
              rt_subject = "";
              rt_approver = None;
            }
      | _ -> None)
  | _ -> None

let parse_for_each_ref raw : raw_tag list =
  let records =
    if String.contains raw '\x1e' then
      String.split_on_char '\x1e' raw
      |> List.filter (fun r -> String.trim r <> "")
    else split_nonempty_lines raw in
  List.filter_map parse_tag_record records

let fold_numstat_lines lines =
  List.fold_left
    (fun (files, ins, dels, bin) line ->
      match String.split_on_char '\t' line with
      | a :: b :: _ :: _ -> (
          let a = String.trim a and b = String.trim b in
          if a = "-" || b = "-" then (files + 1, ins, dels, bin + 1)
          else
            match (int_of_string_opt a, int_of_string_opt b) with
            | Some i, Some d -> (files + 1, ins + i, dels + d, bin)
            | _ -> (files, ins, dels, bin))
      | _ -> (files, ins, dels, bin))
    (0, 0, 0, 0) lines

let parse_git_log_numstat raw : raw_commit list =
  String.split_on_char '\x1e' raw
  |> List.filter_map (fun record ->
         if String.trim record = "" then None
         else
           let header, stat_lines =
             match String.index_opt record '\n' with
             | None -> (record, [])
             | Some i ->
                 let h = String.sub record 0 i in
                 let rest = String.sub record (i + 1) (String.length record - i - 1) in
                 (h, split_nonempty_lines rest) in
           match String.split_on_char '\x00' header with
           | sha :: at_s :: ct_s :: ae :: an :: subj :: rest -> (
               let refs = String.trim (String.concat "\x00" rest) in
               match
                 ( int_of_string_opt (String.trim at_s),
                   int_of_string_opt (String.trim ct_s) )
               with
               | Some rc_author_ts_s, Some rc_commit_ts_s when String.trim sha <> "" ->
                   let rc_files, rc_ins, rc_dels, rc_binary =
                     fold_numstat_lines stat_lines in
                   Some
                     {
                       rc_sha = String.trim sha;
                       rc_author_ts_s;
                       rc_commit_ts_s;
                       rc_author_email = String.trim ae;
                       rc_author_name = String.trim an;
                       rc_subject = String.trim subj;
                       rc_refs = refs;
                       rc_files;
                       rc_ins;
                       rc_dels;
                       rc_binary;
                     }
               | _ -> None)
           | _ -> None)

let slug_of_quest_json_path path =
  let p = String.trim path in
  match Util.strip_prefix ~prefix:"docs/quests/" p with
  | None -> None
  | Some rest -> (
      match String.split_on_char '/' rest with
      | [ slug; "quest.json" ] when slug <> "" -> Some slug
      | _ -> None)

(* Parse `git log --branches --diff-filter=A --format=format:%x1e%H%x00%at --name-only -- docs/quests/*/quest.json`.
   Keeps the earliest author timestamp per quest slug (deterministic SHA tie-break). *)
let parse_scoped_quests_log raw : (string * int * string) list =
  let tbl : (string, int * string) Hashtbl.t = Hashtbl.create 32 in
  String.split_on_char '\x1e' raw
  |> List.iter (fun record ->
         if String.trim record <> "" then
           match split_nonempty_lines record with
           | header :: paths -> (
               match String.split_on_char '\x00' header with
               | [ sha; ts_raw ] -> (
                   match int_of_string_opt (String.trim ts_raw) with
                   | Some ts_s when String.trim sha <> "" ->
                       let sha = String.trim sha in
                       List.iter
                         (fun p ->
                           match slug_of_quest_json_path p with
                           | None -> ()
                           | Some slug -> (
                               match Hashtbl.find_opt tbl slug with
                               | None -> Hashtbl.replace tbl slug (ts_s, sha)
                               | Some (prev_ts, prev_sha) ->
                                   if ts_s < prev_ts || (ts_s = prev_ts && String.compare sha prev_sha < 0)
                                   then Hashtbl.replace tbl slug (ts_s, sha)))
                         paths
                   | _ -> ())
               | _ -> ())
           | [] -> ());
  Hashtbl.fold (fun slug (ts_s, sha) acc -> (slug, ts_s, sha) :: acc) tbl []
  |> List.sort (fun (a, _, _) (b, _, _) -> String.compare a b)

(* ---------- Canonical past-tense transition mappings ---------- *)

let normalize_red_ink_event = function
  | "start" -> Some "started"
  | "finish" -> Some "finished"
  | "cancel" -> Some "canceled"
  | _ -> None

let normalize_map_event = function
  | "start" -> Some "started"
  | "wave_pass" -> Some "wave_passed"
  | "promote" -> Some "promoted"
  | "cancel" -> Some "canceled"
  | _ -> None

(* ---------- Event constructors ---------- *)

let opt_str_json = function Some s -> `String s | None -> `Null
let opt_int_json = function Some n -> `Int n | None -> `Null

let short_sha sha =
  if String.length sha <= 7 then sha else String.sub sha 0 7

let event_of_tag ~repo ~quest_opt (t : raw_tag) : event =
  let cleaned = strip_tag_heading ~tag:t.rt_tag t.rt_subject in
  let linked_by = Option.map (fun _ -> "quests.release_tag") quest_opt in
  {
    ev_id = Printf.sprintf "bp3:release:%s:%s" repo t.rt_tag;
    ev_ts = Db.format_utc_iso t.rt_ts_s;
    ev_ts_s = t.rt_ts_s;
    ev_repo = repo;
    ev_kind = Release;
    ev_ref = t.rt_tag;
    ev_title = cleaned;
    ev_meta =
      [
        ("sha", `String t.rt_sha);
        ("tag_subject", `String t.rt_subject);
        ("quest", opt_str_json quest_opt);
        ("linked_by", opt_str_json linked_by);
      ]
      @ (match t.rt_approver with
         | Some a -> [ ("approver", `String a) ]
         | None -> []);
  }

let event_of_scoped ~repo (q : raw_scoped) : event =
  let title =
    match q.rq_title with
    | Some t when String.trim t <> "" -> String.trim t
    | _ -> q.rq_slug in
  {
    ev_id = Printf.sprintf "bp3:quest:%s:%s:scoped" repo q.rq_slug;
    ev_ts = Db.format_utc_iso q.rq_ts_s;
    ev_ts_s = q.rq_ts_s;
    ev_repo = repo;
    ev_kind = Quest;
    ev_ref = q.rq_slug;
    ev_title = title;
    ev_meta =
      [
        ("event", `String "scoped");
        ("file_status", opt_str_json q.rq_status);
        ("commit_sha", `String q.rq_commit_sha);
      ];
  }

let event_of_commit ~repo ~quest_opt (c : raw_commit) : event =
  let ssha = short_sha c.rc_sha in
  {
    ev_id = Printf.sprintf "bp3:commit:%s:%s" repo c.rc_sha;
    ev_ts = Db.format_utc_iso c.rc_author_ts_s;
    ev_ts_s = c.rc_author_ts_s;
    ev_repo = repo;
    ev_kind = Commit;
    ev_ref = ssha;
    ev_title = c.rc_subject;
    ev_meta =
      [
        ("sha", `String c.rc_sha);
        ("short_sha", `String ssha);
        ("author_ts_s", `Int c.rc_author_ts_s);
        ("commit_ts_s", `Int c.rc_commit_ts_s);
        ("author_email", `String c.rc_author_email);
        ("author_name", `String c.rc_author_name);
        ("refs", `String c.rc_refs);
        ("quest", opt_str_json quest_opt);
        ("files_changed", `Int c.rc_files);
        ("insertions", `Int c.rc_ins);
        ("deletions", `Int c.rc_dels);
        ("binary_files", `Int c.rc_binary);
      ];
  }

(* ---------- Pure assembly, linking, sorting & truncation ---------- *)

let compare_event (a : event) (b : event) =
  match Int.compare a.ev_ts_s b.ev_ts_s with
  | 0 -> (
      match String.compare a.ev_repo b.ev_repo with
      | 0 -> (
          match Int.compare (kind_rank a.ev_kind) (kind_rank b.ev_kind) with
          | 0 -> String.compare a.ev_id b.ev_id
          | c -> c)
      | c -> c)
  | c -> c

let dedup_sorted_events (events : event list) : event list =
  let rec go prev acc = function
    | [] -> List.rev acc
    | ev :: rest ->
        if prev = Some ev.ev_id then go prev acc rest
        else go (Some ev.ev_id) (ev :: acc) rest in
  go None [] events

let slice_newest_n n (sorted_asc : event list) : event list * bool =
  let total = List.length sorted_asc in
  if total <= n then (sorted_asc, false)
  else
    let drop = total - n in
    let rec drop_k k xs =
      if k <= 0 then xs
      else match xs with [] -> [] | _ :: tl -> drop_k (k - 1) tl in
    (drop_k drop sorted_asc, true)

let link_and_assemble
    ~(query : query)
    ~(repos : repo_scan list)
    ~(sqlite_events : event list)
    ~(release_quest_map : (string * string, string) Hashtbl.t)
    ~(commit_quest_map : (string * string, string) Hashtbl.t)
    ~(git_by_repo : repo_git_data list)
    ~(warnings : warning list) : report =
  let git_events =
    git_by_repo
    |> List.concat_map (fun g ->
           let tag_evs =
             if wants_kind query Release then
               List.map
                 (fun t ->
                   let q_opt = Hashtbl.find_opt release_quest_map (g.rg_repo, t.rt_tag) in
                   event_of_tag ~repo:g.rg_repo ~quest_opt:q_opt t)
                 g.rg_tags
             else [] in
           let scoped_evs =
             if wants_kind query Quest then
               List.map (event_of_scoped ~repo:g.rg_repo) g.rg_scoped
             else [] in
           let commit_evs =
             if wants_kind query Commit then
               g.rg_commits
               |> List.filter (fun c ->
                      match_author g.rg_author_filter
                        ~email:c.rc_author_email ~name:c.rc_author_name)
               |> List.map (fun c ->
                      let q_opt = Hashtbl.find_opt commit_quest_map (g.rg_repo, c.rc_sha) in
                      event_of_commit ~repo:g.rg_repo ~quest_opt:q_opt c)
             else [] in
           tag_evs @ scoped_evs @ commit_evs) in
  let in_window ev =
    ev.ev_ts_s >= query.window.from_s
    && ev.ev_ts_s <= query.window.to_s
    && wants_kind query ev.ev_kind in
  let sorted =
    (sqlite_events @ git_events)
    |> List.filter in_window
    |> List.sort compare_event
    |> dedup_sorted_events in
  let final_events, truncated =
    match query.limit with
    | None -> (sorted, false)
    | Some n -> slice_newest_n n sorted in
  let sorted_repos =
    List.sort (fun (a : repo_scan) (b : repo_scan) -> String.compare a.rs_name b.rs_name) repos in
  {
    rep_window = query.window;
    rep_repos = sorted_repos;
    rep_events = final_events;
    rep_truncated = truncated;
    rep_warnings = warnings;
  }

(* ---------- Deterministic JSON & table renderers ---------- *)

let warning_to_json (w : warning) : Yojson.Safe.t =
  `Assoc
    [
      ("code", `String w.w_code);
      ("repo", opt_str_json w.w_repo);
      ("root_path", opt_str_json w.w_root);
      ("detail", `String w.w_detail);
    ]

let repo_scan_to_json (r : repo_scan) : Yojson.Safe.t =
  `Assoc
    [
      ("name", `String r.rs_name);
      ("root_path", `String r.rs_root);
      ("mode", `String r.rs_mode);
      ("scanned", `Bool r.rs_scanned);
      ("author_filter", `List (List.map (fun s -> `String s) r.rs_author_filter));
    ]

let event_to_json (e : event) : Yojson.Safe.t =
  `Assoc
    [
      ("id", `String e.ev_id);
      ("ts", `String e.ev_ts);
      ("ts_s", `Int e.ev_ts_s);
      ("repo", `String e.ev_repo);
      ("kind", `String (kind_to_string e.ev_kind));
      ("ref", `String e.ev_ref);
      ("title", `String e.ev_title);
      ("meta", `Assoc e.ev_meta);
    ]

let to_json (rep : report) : Yojson.Safe.t =
  `Assoc
    [
      ("ok", `Bool true);
      ( "window",
        `Assoc
          [
            ("from", `String rep.rep_window.from_iso);
            ("to", `String rep.rep_window.to_iso);
            ("from_s", `Int rep.rep_window.from_s);
            ("to_s", `Int rep.rep_window.to_s);
          ] );
      ("repos", `List (List.map repo_scan_to_json rep.rep_repos));
      ("truncated", `Bool rep.rep_truncated);
      ("events", `List (List.map event_to_json rep.rep_events));
      ("warnings", `List (List.map warning_to_json rep.rep_warnings));
    ]

let truncate_cell max_len s =
  let clean =
    String.map (fun c -> if c = '\n' || c = '\r' || c = '\t' then ' ' else c) s in
  if String.length clean <= max_len then clean
  else String.sub clean 0 (max 0 (max_len - 1)) ^ "~"

let kind_label (e : event) =
  let base = kind_to_string e.ev_kind in
  match List.assoc_opt "event" e.ev_meta with
  | Some (`String sub) when sub <> "" -> base ^ ":" ^ sub
  | _ -> base

let to_table (rep : report) : string =
  let rows =
    List.map
      (fun e ->
        let ts_short =
          if String.length e.ev_ts >= 16 then String.sub e.ev_ts 0 16 ^ "Z"
          else e.ev_ts in
        [
          ts_short;
          e.ev_repo;
          kind_label e;
          truncate_cell 36 e.ev_ref;
          truncate_cell 64 e.ev_title;
        ])
      rep.rep_events in
  let body = Db.format_table [ "TS"; "REPO"; "KIND"; "REF"; "TITLE" ] rows in
  let trunc_note =
    if rep.rep_truncated then "\n(truncated to newest --limit entries)\n" else "" in
  let warn_block =
    match rep.rep_warnings with
    | [] -> ""
    | ws ->
        let lines =
          List.map
            (fun w ->
              let who = match w.w_repo with Some r -> r ^ ": " | None -> "" in
              Printf.sprintf "  - [%s] %s%s" w.w_code who w.w_detail)
            ws in
        "\nWarnings:\n" ^ String.concat "\n" lines ^ "\n" in
  body ^ trunc_note ^ warn_block
