(* config — read-only machine-local bp3 config view:
   reads thresholds (setup_slow_s, depth_cap) from SQLite kv_config
   (retiring .git/bp3/config.json) and open desks via Worktree.load_records
   without ever writing to .git/ on read. *)
open Gitx

let config_dir () =
  match git_common_dir () with
  | None -> None
  | Some abs ->
      let canon = try Unix.realpath abs with Unix.Unix_error _ -> abs in
      Some (Filename.concat canon "bp3")

type thresholds = { setup_slow_s : int; depth_cap : int }

let default_thresholds = { setup_slow_s = 180; depth_cap = 3 }

let thresholds_json t =
  `Assoc [("setup_slow_s", `Int t.setup_slow_s); ("depth_cap", `Int t.depth_cap)]

let thresholds_of_kv pairs =
  let positive_or key default =
    match List.assoc_opt key pairs |> fun o -> Option.bind o int_of_string_opt with
    | Some n when n >= 1 -> n
    | _ -> default
  in
  {
    setup_slow_s = positive_or "setup_slow_s" default_thresholds.setup_slow_s;
    depth_cap = positive_or "depth_cap" default_thresholds.depth_cap;
  }

let load_thresholds () =
  let p = Db.resolve_path () in
  if p <> ":memory:" && not (Sys.file_exists p) then default_thresholds
  else
    try
      let pairs =
        Kv_config.list () |> List.map (fun (k, v, _) -> (k, v))
      in
      thresholds_of_kv pairs
    with Db.Error _ -> default_thresholds

let list_desks () =
  Worktree.load_records ()
  |> List.filter_map (fun (r : Worktree.record) ->
       if r.r_path <> "" then Some (json_str r.r_path) else None)

let today_ymd () =
  let tm = Unix.gmtime (Unix.time ()) in
  Printf.sprintf "%04d-%02d-%02d" (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday

let context_summary_json ~today = function
  | Some (doc : Context_spec.t) ->
      let grading_rules =
        match doc.grading with Some g -> List.length g.gc_rules | None -> 0 in
      let craft_rule_ids =
        match doc.craft with
        | Some c -> List.map (fun (r : Context_spec.craft_rule) -> r.cr_id) c.crc_rules
        | None -> [] in
      let claims_cnt =
        match doc.claims with Some c -> List.length c.cc_claims | None -> 0 in
      let stale = Context_spec.stale_context_claims ~today doc in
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
      let t = load_thresholds () in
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
        match Context_spec.load_opt ?expected_repo (current_root ()) with
        | Ok opt -> opt
        | Error errs ->
            err Names.e_invalid_concepts
              (`Assoc [("file", json_str Layout.repo_context_file);
                       ("errors", `List (List.map json_str errs))])
              ("Invalid " ^ Layout.repo_context_file ^ ": " ^ String.concat "; " errs) 1 in
      let concepts_json =
        match context_doc_opt with
        | Some doc ->
            Concepts.to_json {
              Concepts.version = doc.version;
              repo = doc.repo;
              summary = doc.summary;
              terms = doc.terms.tc_terms;
              namespaces = doc.terms.tc_namespaces;
              invariants = doc.terms.tc_invariants;
            }
        | None -> `Null in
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
