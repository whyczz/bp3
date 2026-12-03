(* config — read-only machine-local bp3 config view:
   reads <git-common-dir>/bp3/config.json (optional machine settings)
   and open desks via Worktree.load_records without ever writing to .git/ on read. *)
open Gitx

let config_dir () =
  match git_common_dir () with
  | None -> None
  | Some abs ->
      let canon = try Unix.realpath abs with _ -> abs in
      Some (Filename.concat canon "bp3")

let config_file dir = Filename.concat dir "config.json"

type thresholds = { setup_slow_s : int; depth_cap : int }

let default_thresholds = { setup_slow_s = 180; depth_cap = 3 }

let thresholds_json t =
  `Assoc [("setup_slow_s", `Int t.setup_slow_s); ("depth_cap", `Int t.depth_cap)]

let thresholds_of_json j =
  let scope = match Util.get_obj j "thresholds" with Some t -> t | None -> j in
  { setup_slow_s = Util.get_int scope "setup_slow_s" default_thresholds.setup_slow_s;
    depth_cap = Util.get_int scope "depth_cap" default_thresholds.depth_cap }

let load_thresholds dir =
  let path = config_file dir in
  if not (Sys.file_exists path) then default_thresholds
  else
    try thresholds_of_json (Yojson.Safe.from_string (read_file_or path ""))
    with _ -> default_thresholds

let list_desks () =
  Worktree.load_records ()
  |> List.filter_map (fun (r : Worktree.record) ->
       if r.r_path <> "" then Some (json_str r.r_path) else None)

let today_ymd () =
  let tm = Unix.gmtime (Unix.time ()) in
  Printf.sprintf "%04d-%02d-%02d" (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday

let context_summary_json ~today = function
  | Some (doc : Governance.t) ->
      let grading_rules =
        match doc.grading with Some g -> List.length g.gc_rules | None -> 0 in
      let craft_rule_ids =
        match doc.craft with
        | Some c -> List.map (fun (r : Governance.craft_rule) -> r.cr_id) c.crc_rules
        | None -> [] in
      let claims_cnt =
        match doc.claims with Some c -> List.length c.cc_claims | None -> 0 in
      let stale = Governance.stale_context_claims ~today doc in
      `Assoc [
        ("present", `Bool true);
        ("repo", json_str doc.repo);
        ("terms", `Int (List.length doc.terms.tc_terms));
        ("rules", `Int (List.length doc.rules.rc_rules));
        ("grading_rules", `Int grading_rules);
        ("craft_rules", `Int (List.length craft_rule_ids));
        ("craft_rule_ids", `List (List.map json_str craft_rule_ids));
        ("claims", `Int claims_cnt);
        ("stale_claims", `List (List.map json_str stale));
      ]
  | None ->
      `Assoc [
        ("present", `Bool false);
        ("terms", `Int 0);
        ("rules", `Int 0);
        ("grading_rules", `Int 0);
        ("craft_rules", `Int 0);
        ("craft_rule_ids", `List []);
        ("claims", `Int 0);
        ("stale_claims", `List []);
      ]

let view ~source =
  ignore source;
  match config_dir () with
  | None ->
      err Names.e_not_found (`Assoc [])
        "No bp3 config store: not inside a git repository." 1
  | Some dir ->
      let t = load_thresholds dir in
      let (repo_cfg_opt, repo_cfg_json, warnings_field) =
        match Backpack.load_opt (current_root ()) with
        | Ok (Some cfg) -> (Some cfg, Backpack.to_json cfg, [])
        | Ok None -> (None, `Null, [("warnings", `List [ Backpack.warning_no_repo_config () ])])
        | Error detail ->
            err Names.e_invalid_config
              (`Assoc [("file", json_str Layout.manifest_file); ("detail", json_str detail)])
              ("Invalid " ^ Layout.manifest_file ^ ": " ^ detail) 1 in
      let expected_repo = Option.map (fun (c : Backpack.t) -> c.repo) repo_cfg_opt in
      let context_doc_opt =
        match Governance.load_opt ?expected_repo (current_root ()) with
        | Ok opt -> opt
        | Error errs ->
            err Names.e_invalid_concepts
              (`Assoc [("file", json_str Layout.repo_context_file);
                       ("errors", `List (List.map json_str errs))])
              ("Invalid " ^ Layout.repo_context_file ^ ": " ^ String.concat "; " errs) 1 in
      let concepts_json =
        match Concepts.load_opt ?expected_repo (current_root ()) with
        | Ok (Some doc) -> Concepts.to_json doc
        | Ok None -> `Null
        | Error errs ->
            err Names.e_invalid_concepts
              (`Assoc [("file", json_str Layout.concepts_file);
                       ("errors", `List (List.map json_str errs))])
              ("Invalid " ^ Layout.concepts_file ^ ": " ^ String.concat "; " errs) 1 in
      let today = today_ymd () in
      `Assoc ([ ("ok", `Bool true);
                ("config_dir", json_str dir);
                ("mode", json_str (repo_mode ()));
                ("thresholds", thresholds_json t);
                ("desks", `List (list_desks ()));
                ("repo_config", repo_cfg_json);
                ("context", context_summary_json ~today context_doc_opt);
                ("concepts", concepts_json) ]
              @ warnings_field)
