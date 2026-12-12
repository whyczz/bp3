(* registry — 100% pure OCaml core for `bp3 registry list|find|status|up|rollback|history`.
   Zero I/O, zero mutable refs. Owns entry projection (composable tool + service),
   capability matching & wired-first Data-Plane ranking, Stow symlink inspection &
   planning, zero-subprocess per-repo skill marker classification, lifecycle &
   promote_from service gates, and JSON/table renderers. *)

type entry_type = Type_tool | Type_service

let valid_entry_types = [ "tool"; "service" ]

let entry_type_of_string = function
  | "tool" -> Some Type_tool
  | "service" -> Some Type_service
  | _ -> None

let entry_type_to_string = function
  | Type_tool -> "tool"
  | Type_service -> "service"

type target_summary = {
  ts_name : string;
  ts_kind : string;
  ts_trigger : string;
  ts_promote_from : string option;
}

type registry_entry = {
  re_repo_id : int;
  re_name : string;
  re_root : string;
  re_lifecycle : Backpack.lifecycle;
  re_types : entry_type list;
  re_targets : target_summary list;
  re_provides : string list;
  re_requires : string list;
  re_summary : string;
  re_backpack : Backpack.t;
}

let entry_of_backpack ~repo_id ~name ~root ~summary (cfg : Backpack.t) : registry_entry option =
  let has_tool = Backpack.has_domain Backpack.Llm_tool cfg in
  let service_targets =
    match cfg.deployment with
    | Some dm -> dm.dm_targets
    | None -> [] in
  let has_service = service_targets <> [] in
  if (not has_tool) && (not has_service) && cfg.provides = [] && cfg.requires = [] then None
  else
    let re_types =
      (if has_tool then [ Type_tool ] else [])
      @ (if has_service then [ Type_service ] else []) in
    let tool_target =
      if has_tool then
        [ { ts_name = "local_tool"; ts_kind = "local_tool";
            ts_trigger = "on_release"; ts_promote_from = None } ]
      else [] in
    let svc_summaries =
      List.map (fun (dt : Backpack.deploy_target) ->
        { ts_name = dt.dt_name;
          ts_kind = Backpack.target_kind_to_string dt.dt_kind;
          ts_trigger = Backpack.trigger_policy_to_string dt.dt_trigger;
          ts_promote_from = dt.dt_promote_from })
        service_targets in
    Some {
      re_repo_id = repo_id;
      re_name = name;
      re_root = root;
      re_lifecycle = cfg.lifecycle;
      re_types;
      re_targets = tool_target @ svc_summaries;
      re_provides = cfg.provides;
      re_requires = cfg.requires;
      re_summary = summary;
      re_backpack = cfg;
    }

let filter_by_type ty_opt entries =
  match ty_opt with
  | None -> entries
  | Some ty -> List.filter (fun (e : registry_entry) -> List.mem ty e.re_types) entries

let effective_bin_of_backpack (cfg : Backpack.t) =
  match cfg.tool with
  | Some { tm_bin = Some b; _ } -> b
  | _ -> cfg.repo

let tool_aliases_of_backpack (cfg : Backpack.t) =
  match cfg.tool with
  | Some tm -> tm.tm_aliases
  | None -> []

(* ---------- Capability matching & Data-Plane ranking ---------- *)

type match_kind = Match_exact | Match_prefix | Match_keyword

let match_kind_to_string = function
  | Match_exact -> "exact"
  | Match_prefix -> "prefix"
  | Match_keyword -> "keyword"

let match_kind_rank = function
  | Match_exact -> 0
  | Match_prefix -> 1
  | Match_keyword -> 2

let match_capability ~pattern cap : match_kind option =
  let plen = String.length pattern in
  if plen = 0 then None
  else if pattern.[plen - 1] = '*' then
    let prefix = String.sub pattern 0 (plen - 1) in
    if prefix <> "" && String.starts_with ~prefix cap then Some Match_prefix else None
  else if cap = pattern then Some Match_exact
  else None

let best_match_kind a b =
  match a, b with
  | Some x, Some y -> if match_kind_rank x <= match_kind_rank y then Some x else Some y
  | Some x, None | None, Some x -> Some x
  | None, None -> None

let match_provides ~pattern provides : match_kind option =
  List.fold_left
    (fun acc cap -> best_match_kind acc (match_capability ~pattern cap))
    None provides

let contains_ci ~needle haystack =
  let n = String.lowercase_ascii needle in
  let h = String.lowercase_ascii haystack in
  let nlen = String.length n in
  let hlen = String.length h in
  if nlen = 0 then true
  else if nlen > hlen then false
  else
    let rec loop i =
      if i > hlen - nlen then false
      else if String.sub h i nlen = n then true
      else loop (i + 1) in
    loop 0

let match_keyword ~query (e : registry_entry) : bool =
  contains_ci ~needle:query e.re_name
  || contains_ci ~needle:query e.re_summary
  || List.exists (contains_ci ~needle:query) e.re_provides

let match_entry ~query ~provides (e : registry_entry) : match_kind option =
  let prov_match =
    match provides with
    | None -> None
    | Some pat -> match_provides ~pattern:pat e.re_provides in
  let kw_match =
    match query with
    | None -> None
    | Some q -> if match_keyword ~query:q e then Some Match_keyword else None in
  match provides, query with
  | Some _, Some _ ->
      (match prov_match, kw_match with
       | Some pk, Some _ -> Some pk
       | _ -> None)
  | Some _, None -> prov_match
  | None, Some _ -> kw_match
  | None, None -> None

type find_match = {
  fm_name : string;
  fm_types : entry_type list;
  fm_state : string;
  fm_wired : bool;
  fm_bin : string option;
  fm_bin_resolved : string option;
  fm_provides : string list;
  fm_summary : string;
  fm_teach_cmd : string option;
  fm_remediation_cmd : string option;
  fm_match_kind : match_kind;
}

let rank_find_matches (matches : find_match list) : find_match list =
  List.sort
    (fun a b ->
      let c1 = compare (match_kind_rank a.fm_match_kind) (match_kind_rank b.fm_match_kind) in
      if c1 <> 0 then c1
      else
        let c2 = compare (not a.fm_wired) (not b.fm_wired) in
        if c2 <> 0 then c2
        else String.compare a.fm_name b.fm_name)
    matches

(* ---------- Stow-discipline 2A symlink inspection & planning ---------- *)

type observed_dest =
  | Dest_missing
  | Dest_dir
  | Dest_file
  | Dest_symlink of { target : string; target_exists : bool }

type link_state =
  | Link_ok
  | Link_missing
  | Link_drifted
  | Link_broken
  | Link_conflict

let link_state_to_string = function
  | Link_ok -> "ok"
  | Link_missing -> "missing"
  | Link_drifted -> "drifted"
  | Link_broken -> "broken"
  | Link_conflict -> "conflict"

type link_plan =
  | Link_skip
  | Link_create
  | Link_replace
  | Link_refuse of string

let strip_trailing_slash p =
  let n = String.length p in
  if n > 1 && p.[n - 1] = '/' then String.sub p 0 (n - 1) else p

let is_within_root ~root path =
  let r = strip_trailing_slash root in
  path = r || String.starts_with ~prefix:(r ^ "/") path

let inspect_and_plan ~force ~repo_root ~expected observed : link_state * link_plan =
  match observed with
  | Dest_missing -> (Link_missing, Link_create)
  | Dest_dir ->
      (Link_conflict,
       Link_refuse "destination is a real directory (refused even with --force)")
  | Dest_file ->
      let plan =
        if force then Link_replace
        else Link_refuse "foreign regular file at destination (re-run with --force to replace)" in
      (Link_conflict, plan)
  | Dest_symlink { target_exists = false; _ } ->
      (Link_broken, Link_replace)
  | Dest_symlink { target; target_exists = true } when target = expected ->
      (Link_ok, Link_skip)
  | Dest_symlink { target; target_exists = true } when is_within_root ~root:repo_root target ->
      (Link_drifted, Link_replace)
  | Dest_symlink { target; target_exists = true } ->
      let plan =
        if force then Link_replace
        else
          Link_refuse
            (Printf.sprintf "foreign live symlink -> %s (re-run with --force to replace)" target) in
      (Link_conflict, plan)

(* ---------- Zero-subprocess per-repo skill marker classification ---------- *)

type skill_state =
  | Skill_ok
  | Skill_missing
  | Skill_conflict

let skill_state_to_string = function
  | Skill_ok -> "ok"
  | Skill_missing -> "missing"
  | Skill_conflict -> "conflict"

let repo_skill_marker_prefix ~repo =
  Printf.sprintf "%s for %s." Tool.tool_marker_prefix repo

let has_repo_tool_marker ~repo text =
  let prefix = repo_skill_marker_prefix ~repo in
  String.split_on_char '\n' text
  |> List.exists (String.starts_with ~prefix)

let classify_skill ~repo content_opt : skill_state =
  match content_opt with
  | None -> Skill_missing
  | Some text ->
      if has_repo_tool_marker ~repo text then Skill_ok
      else Skill_conflict

(* ---------- 2B service ledger row, lifecycle gate, & promote_from check ---------- *)

type deployment_row = {
  dr_id : int;
  dr_repo_id : int;
  dr_repo_name : string;
  dr_target : string;
  dr_kind : string;
  dr_ref_tag : string option;
  dr_commit_sha : string option;
  dr_status : string;
  dr_exit_code : int;
  dr_triggered_by : string;
  dr_detail : string;
  dr_created_at : string;
}

let check_gate ~lifecycle ~decider (target : Backpack.deploy_target) : (unit, string * string) result =
  match lifecycle with
  | Backpack.Alpha -> Ok ()
  | Backpack.Beta | Backpack.Prod ->
      if target.dt_requires_human_in_beta_prod && decider <> "human" then
        Error
          (Names.e_human_required,
           Printf.sprintf
             "target %S in %s lifecycle requires explicit human approval (set BP3_DECIDER=human)"
             target.dt_name (Backpack.lifecycle_to_string lifecycle))
      else Ok ()

let check_promote ~force ~(target : Backpack.deploy_target) ~ref_tag ~commit_sha
    (source_latest : deployment_row option) : (unit, string * string) result =
  if force then Ok ()
  else
    match target.dt_promote_from with
    | None -> Ok ()
    | Some src ->
        (match source_latest with
         | None ->
             Error
               (Names.e_promote_unmet,
                Printf.sprintf
                  "target %S requires a verified ok deployment to %S first (pass --force to override)"
                  target.dt_name src)
         | Some row when row.dr_status <> "ok" ->
             Error
               (Names.e_promote_unmet,
                Printf.sprintf
                  "source target %S latest deployment status is %S (expected ok; pass --force to override)"
                  src row.dr_status)
         | Some row ->
             let sha_mismatch =
               match commit_sha with
               | Some want -> row.dr_commit_sha <> Some want
               | None -> false in
             let ref_mismatch =
               match ref_tag, row.dr_ref_tag with
               | Some want, Some got -> want <> got
               | Some _, None when commit_sha = None -> true
               | _ -> false in
             if sha_mismatch || ref_mismatch then
               Error
                 (Names.e_promote_unmet,
                  Printf.sprintf
                    "source target %S latest ok deployment (ref=%s sha=%s) does not match requested (ref=%s sha=%s); deploy %S first or pass --force"
                    src
                    (Option.value ~default:"-" row.dr_ref_tag)
                    (Option.value ~default:"-" row.dr_commit_sha)
                    (Option.value ~default:"-" ref_tag)
                    (Option.value ~default:"-" commit_sha)
                    src)
             else Ok ())

let classify_service_state ~latest_row ~latest_tag : string =
  match latest_row with
  | None -> "never_deployed"
  | Some row ->
      (match row.dr_status with
       | "failed" -> "failed"
       | "rolled_back" -> "rolled_back"
       | "ok" ->
           (match latest_tag, row.dr_ref_tag with
            | Some lt, Some rt when lt <> rt -> "behind"
            | Some _, None -> "behind"
            | _ -> "ok")
       | other -> other)

(* ---------- Status, up, rollback result models ---------- *)

type link_status = {
  ls_kind : string; (* "bin" | "alias" | "pi_extension" *)
  ls_dest : string;
  ls_expected : string;
  ls_actual : string option;
  ls_state : link_state;
}

type skill_status = {
  ss_skill : string;
  ss_dest : string;
  ss_state : skill_state;
}

type probe_health = {
  ph_state : string; (* "ok" | "unhealthy" | "skipped" | "unconfigured" *)
  ph_status : int option;
  ph_exit_code : int option;
  ph_detail : string;
}

type service_target_status = {
  sts_target : string;
  sts_kind : string;
  sts_state : string;
  sts_deployed_ref : string option;
  sts_deployed_sha : string option;
  sts_latest_tag : string option;
  sts_deployed_at : string option;
  sts_health : probe_health option;
}

type require_status = {
  rs_capability : string;
  rs_ok : bool;
  rs_providers : string list;
}

type entry_status = {
  es_name : string;
  es_root : string;
  es_lifecycle : Backpack.lifecycle;
  es_types : entry_type list;
  es_ok : bool;
  es_tool_links : link_status list option;
  es_tool_skills : skill_status list option;
  es_tool_health : probe_health option;
  es_service_targets : service_target_status list option;
  es_requires : require_status list option;
}

type up_result = {
  ur_name : string;
  ur_target : string;
  ur_kind : string;
  ur_ok : bool;
  ur_built : bool option;
  ur_links : link_status list option;
  ur_skills_installed : string list option;
  ur_skills_skipped : string list option;
  ur_check : Tool.check_report option;
  ur_exit_code : int option;
  ur_deployment_id : int option;
  ur_status : string; (* "ok" | "failed" | "skipped" | "dry_run" *)
  ur_detail : string option;
  ur_dry_run_plan : Yojson.Safe.t option;
}

type rollback_result = {
  rr_name : string;
  rr_target : string;
  rr_ref : string option;
  rr_ok : bool;
  rr_dry_run : bool;
  rr_status : string; (* "rolled_back" | "failed" | "dry_run" *)
  rr_deployment_id : int option;
  rr_exit_code : int;
  rr_detail : string;
  rr_dry_run_plan : Yojson.Safe.t option;
}

(* ---------- JSON & table renderers ---------- *)

let opt_str_field k = function Some s -> [ (k, `String s) ] | None -> []
let opt_int_field k = function Some n -> [ (k, `Int n) ] | None -> []
let opt_bool_field k = function Some b -> [ (k, `Bool b) ] | None -> []
let str_list_json xs = `List (List.map (fun s -> `String s) xs)
let types_json ts = `List (List.map (fun t -> `String (entry_type_to_string t)) ts)

let target_summary_to_json (ts : target_summary) =
  `Assoc (
    [
      ("name", `String ts.ts_name);
      ("kind", `String ts.ts_kind);
      ("trigger", `String ts.ts_trigger);
    ]
    @ opt_str_field "promote_from" ts.ts_promote_from
  )

let entry_to_json (e : registry_entry) =
  `Assoc [
    ("name", `String e.re_name);
    ("root_path", `String e.re_root);
    ("lifecycle", `String (Backpack.lifecycle_to_string e.re_lifecycle));
    ("types", types_json e.re_types);
    ("targets", `List (List.map target_summary_to_json e.re_targets));
    ("provides", str_list_json e.re_provides);
    ("requires", str_list_json e.re_requires);
    ("summary", `String e.re_summary);
  ]

let list_to_json entries =
  `Assoc [
    ("ok", `Bool true);
    ("entries", `List (List.map entry_to_json entries));
  ]

let format_list_table entries =
  if entries = [] then "No registered tools or services found.\n"
  else
    let rows =
      List.map (fun (e : registry_entry) ->
        let ty = String.concat "," (List.map entry_type_to_string e.re_types) in
        let tgts = String.concat "," (List.map (fun t -> t.ts_name) e.re_targets) in
        [ e.re_name;
          (if ty = "" then "-" else ty);
          Backpack.lifecycle_to_string e.re_lifecycle;
          (if tgts = "" then "-" else tgts);
          e.re_root ])
        entries in
    Db.format_table [ "NAME"; "TYPE"; "LIFECYCLE"; "TARGETS"; "ROOT" ] rows

let find_match_to_json (fm : find_match) =
  `Assoc (
    [
      ("name", `String fm.fm_name);
      ("types", types_json fm.fm_types);
      ("state", `String fm.fm_state);
      ("wired", `Bool fm.fm_wired);
    ]
    @ opt_str_field "bin" fm.fm_bin
    @ opt_str_field "bin_resolved" fm.fm_bin_resolved
    @ [
      ("provides", str_list_json fm.fm_provides);
      ("summary", `String fm.fm_summary);
    ]
    @ opt_str_field "teach_cmd" fm.fm_teach_cmd
    @ opt_str_field "remediation_cmd" fm.fm_remediation_cmd
    @ [ ("match_kind", `String (match_kind_to_string fm.fm_match_kind)) ]
  )

let find_to_json ~provides_mode matches =
  let ranked = rank_find_matches matches in
  let count = List.length ranked in
  let ambiguous = provides_mode && count > 1 in
  `Assoc [
    ("ok", `Bool true);
    ("count", `Int count);
    ("ambiguous", `Bool ambiguous);
    ("matches", `List (List.map find_match_to_json ranked));
  ]

let format_find_table matches =
  let ranked = rank_find_matches matches in
  if ranked = [] then "No matching providers found.\n"
  else
    let rows =
      List.map (fun (fm : find_match) ->
        let ty = String.concat "," (List.map entry_type_to_string fm.fm_types) in
        let bin = Option.value ~default:"-" fm.fm_bin_resolved in
        let hint =
          match fm.fm_remediation_cmd, fm.fm_teach_cmd with
          | Some r, _ -> r
          | None, Some t -> t
          | None, None -> "-" in
        [ fm.fm_name;
          (if ty = "" then "-" else ty);
          match_kind_to_string fm.fm_match_kind;
          (if fm.fm_wired then "wired" else fm.fm_state);
          bin;
          hint ])
        ranked in
    Db.format_table [ "NAME"; "TYPE"; "MATCH"; "STATE"; "BIN"; "NEXT" ] rows

let link_status_to_json (ls : link_status) =
  `Assoc (
    [
      ("kind", `String ls.ls_kind);
      ("dest", `String ls.ls_dest);
      ("expected", `String ls.ls_expected);
    ]
    @ opt_str_field "actual" ls.ls_actual
    @ [ ("state", `String (link_state_to_string ls.ls_state)) ]
  )

let skill_status_to_json (ss : skill_status) =
  `Assoc [
    ("skill", `String ss.ss_skill);
    ("dest", `String ss.ss_dest);
    ("state", `String (skill_state_to_string ss.ss_state));
  ]

let probe_health_to_json (ph : probe_health) =
  `Assoc (
    [ ("state", `String ph.ph_state) ]
    @ opt_int_field "status" ph.ph_status
    @ opt_int_field "exit_code" ph.ph_exit_code
    @ [ ("detail", `String ph.ph_detail) ]
  )

let service_target_status_to_json (sts : service_target_status) =
  `Assoc (
    [
      ("target", `String sts.sts_target);
      ("kind", `String sts.sts_kind);
      ("state", `String sts.sts_state);
    ]
    @ opt_str_field "deployed_ref" sts.sts_deployed_ref
    @ opt_str_field "deployed_sha" sts.sts_deployed_sha
    @ opt_str_field "latest_tag" sts.sts_latest_tag
    @ opt_str_field "deployed_at" sts.sts_deployed_at
    @ (match sts.sts_health with Some h -> [ ("health", probe_health_to_json h) ] | None -> [])
  )

let require_status_to_json (rs : require_status) =
  `Assoc [
    ("capability", `String rs.rs_capability);
    ("ok", `Bool rs.rs_ok);
    ("providers", str_list_json rs.rs_providers);
  ]

let entry_status_to_json (es : entry_status) =
  `Assoc (
    [
      ("name", `String es.es_name);
      ("root_path", `String es.es_root);
      ("lifecycle", `String (Backpack.lifecycle_to_string es.es_lifecycle));
      ("types", types_json es.es_types);
      ("ok", `Bool es.es_ok);
    ]
    @ (match es.es_tool_links with
       | Some xs -> [ ("tool_links", `List (List.map link_status_to_json xs)) ]
       | None -> [])
    @ (match es.es_tool_skills with
       | Some xs -> [ ("tool_skills", `List (List.map skill_status_to_json xs)) ]
       | None -> [])
    @ (match es.es_tool_health with
       | Some h -> [ ("tool_health", probe_health_to_json h) ]
       | None -> [])
    @ (match es.es_service_targets with
       | Some xs -> [ ("service_targets", `List (List.map service_target_status_to_json xs)) ]
       | None -> [])
    @ (match es.es_requires with
       | Some xs -> [ ("requires", `List (List.map require_status_to_json xs)) ]
       | None -> [])
  )

let status_to_json ~probed ~bin_dir ~pi_ext_dir entries =
  let all_ok = List.for_all (fun (e : entry_status) -> e.es_ok) entries in
  `Assoc [
    ("ok", `Bool all_ok);
    ("probed", `Bool probed);
    ("bin_dir", `String bin_dir);
    ("pi_ext_dir", `String pi_ext_dir);
    ("entries", `List (List.map entry_status_to_json entries));
  ]

let format_status_table entries =
  if entries = [] then "No registered tools or services found.\n"
  else
    let rows =
      List.map (fun (es : entry_status) ->
        let ty = String.concat "," (List.map entry_type_to_string es.es_types) in
        let link_summary =
          match es.es_tool_links with
          | None -> "-"
          | Some xs ->
              let bad = List.filter (fun l -> l.ls_state <> Link_ok) xs in
              if bad = [] then Printf.sprintf "links:%d ok" (List.length xs)
              else
                Printf.sprintf "links:%d bad(%s)" (List.length bad)
                  (String.concat "," (List.map (fun l -> link_state_to_string l.ls_state) bad)) in
        let svc_summary =
          match es.es_service_targets with
          | None -> "-"
          | Some xs ->
              String.concat ","
                (List.map (fun s -> Printf.sprintf "%s=%s" s.sts_target s.sts_state) xs) in
        let req_summary =
          match es.es_requires with
          | None | Some [] -> "-"
          | Some xs ->
              let bad = List.filter (fun r -> not r.rs_ok) xs in
              if bad = [] then Printf.sprintf "req:%d ok" (List.length xs)
              else Printf.sprintf "req:%d unmet" (List.length bad) in
        [ es.es_name;
          (if ty = "" then "-" else ty);
          (if es.es_ok then "ok" else "DRIFT");
          link_summary;
          svc_summary;
          req_summary ])
        entries in
    Db.format_table [ "NAME"; "TYPE"; "STATUS"; "TOOL"; "SERVICES"; "REQUIRES" ] rows

let up_result_to_json (ur : up_result) =
  `Assoc (
    [
      ("name", `String ur.ur_name);
      ("target", `String ur.ur_target);
      ("kind", `String ur.ur_kind);
      ("ok", `Bool ur.ur_ok);
    ]
    @ opt_bool_field "built" ur.ur_built
    @ (match ur.ur_links with
       | Some xs -> [ ("links", `List (List.map link_status_to_json xs)) ]
       | None -> [])
    @ (match ur.ur_skills_installed with
       | Some xs -> [ ("skills_installed", str_list_json xs) ]
       | None -> [])
    @ (match ur.ur_skills_skipped with
       | Some xs -> [ ("skills_skipped", str_list_json xs) ]
       | None -> [])
    @ (match ur.ur_check with
       | Some cr -> [ ("check", Tool.check_report_to_json cr) ]
       | None -> [])
    @ opt_int_field "exit_code" ur.ur_exit_code
    @ opt_int_field "deployment_id" ur.ur_deployment_id
    @ [ ("status", `String ur.ur_status) ]
    @ opt_str_field "detail" ur.ur_detail
    @ (match ur.ur_dry_run_plan with Some p -> [ ("plan", p) ] | None -> [])
  )

let up_to_json ~dry_run results =
  let all_ok = List.for_all (fun (r : up_result) -> r.ur_ok) results in
  `Assoc [
    ("ok", `Bool all_ok);
    ("dry_run", `Bool dry_run);
    ("results", `List (List.map up_result_to_json results));
  ]

let format_up_table results =
  let rows =
    List.map (fun (r : up_result) ->
      [ r.ur_name;
        r.ur_target;
        r.ur_kind;
        r.ur_status;
        (match r.ur_deployment_id with Some id -> string_of_int id | None -> "-");
        Option.value ~default:"" r.ur_detail ])
      results in
  Db.format_table [ "NAME"; "TARGET"; "KIND"; "STATUS"; "DEPLOY_ID"; "DETAIL" ] rows

let rollback_to_json (rr : rollback_result) =
  `Assoc (
    [
      ("ok", `Bool rr.rr_ok);
      ("dry_run", `Bool rr.rr_dry_run);
      ("name", `String rr.rr_name);
      ("target", `String rr.rr_target);
    ]
    @ opt_str_field "ref" rr.rr_ref
    @ [ ("status", `String rr.rr_status) ]
    @ opt_int_field "deployment_id" rr.rr_deployment_id
    @ [
      ("exit_code", `Int rr.rr_exit_code);
      ("detail", `String rr.rr_detail);
    ]
    @ (match rr.rr_dry_run_plan with Some p -> [ ("plan", p) ] | None -> [])
  )

let format_rollback_table (rr : rollback_result) =
  Db.format_table [ "NAME"; "TARGET"; "REF"; "STATUS"; "EXIT"; "DETAIL" ]
    [ [ rr.rr_name;
        rr.rr_target;
        Option.value ~default:"-" rr.rr_ref;
        rr.rr_status;
        string_of_int rr.rr_exit_code;
        rr.rr_detail ] ]

let deployment_row_to_json (r : deployment_row) =
  `Assoc (
    [
      ("id", `Int r.dr_id);
      ("repo", `String r.dr_repo_name);
      ("target", `String r.dr_target);
      ("kind", `String r.dr_kind);
    ]
    @ opt_str_field "ref_tag" r.dr_ref_tag
    @ opt_str_field "commit_sha" r.dr_commit_sha
    @ [
      ("status", `String r.dr_status);
      ("exit_code", `Int r.dr_exit_code);
      ("triggered_by", `String r.dr_triggered_by);
      ("detail", `String r.dr_detail);
      ("created_at", `String r.dr_created_at);
    ]
  )

let history_to_json rows =
  `Assoc [
    ("ok", `Bool true);
    ("deployments", `List (List.map deployment_row_to_json rows));
  ]

let format_history_table rows =
  if rows = [] then "No deployments recorded.\n"
  else
    let table_rows =
      List.map (fun (r : deployment_row) ->
        let ref_s = Option.value ~default:"-" r.dr_ref_tag in
        let sha_s =
          match r.dr_commit_sha with
          | Some s when String.length s > 7 -> String.sub s 0 7
          | Some s -> s
          | None -> "-" in
        [ string_of_int r.dr_id;
          r.dr_repo_name;
          r.dr_target;
          r.dr_kind;
          ref_s;
          sha_s;
          r.dr_status;
          r.dr_triggered_by;
          r.dr_created_at ])
        rows in
    Db.format_table
      [ "ID"; "REPO"; "TARGET"; "KIND"; "REF"; "SHA"; "STATUS"; "BY"; "CREATED_AT" ]
      table_rows
