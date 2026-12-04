(* chapter — shared pure Chapter pipeline for bp3 (jsonify chapters.1):
   powers design-time `bp3 q check <quest> [--chapter <id>] [--format json|table]`,
   0-token pre-grade filtering on `handoff`, and Warden design-vs-ledger chapters.
   Pure: no git, no filesystem, no wall clock (callers pass `rc_today`). *)

type chapter_id =
  | Shape
  | Scope
  | Contract
  | Design
  | Decisions
  | Red_chair
  | Nodes

let all_chapter_ids =
  [ Shape; Scope; Contract; Design; Decisions; Red_chair; Nodes ]

let chapter_id_to_string = function
  | Shape -> "shape"
  | Scope -> "scope"
  | Contract -> "contract"
  | Design -> "design"
  | Decisions -> "decisions"
  | Red_chair -> "red_chair"
  | Nodes -> "nodes"

let chapter_id_of_string s =
  match String.lowercase_ascii (String.trim s) with
  | "shape" -> Some Shape
  | "scope" -> Some Scope
  | "contract" -> Some Contract
  | "design" -> Some Design
  | "decisions" -> Some Decisions
  | "red_chair" | "red-chair" -> Some Red_chair
  | "nodes" -> Some Nodes
  | _ -> None

type severity = Critical | Major | Minor

let severity_to_string = function
  | Critical -> "critical"
  | Major -> "major"
  | Minor -> "minor"

let is_blocking = function
  | Critical | Major -> true
  | Minor -> false

type finding = {
  f_chapter : chapter_id;
  f_rule_id : string;
  f_severity : severity;
  f_message : string;
  f_evidence : string option;
}

type repo_ctx = {
  rc_today : string;
  rc_lifecycle : (Backpack.lifecycle * Quest_spec.lifecycle_source) option;
  rc_context : Governance.t option;
  rc_quest : Quest_spec.t;
  rc_map_owns : string list;
  rc_landed_nodes : string list;
}

type chapter_spec = {
  cs_id : chapter_id;
  cs_title : string;
  cs_check : repo_ctx -> finding list;
}

let mk ?evidence chapter rule_id severity message =
  {
    f_chapter = chapter;
    f_rule_id = rule_id;
    f_severity = severity;
    f_message = message;
    f_evidence = evidence;
  }

(* ---------- lifecycle x lane classification ---------- *)

let is_micro_quest (q : Quest_spec.t) =
  q.nodes <> []
  && List.for_all
       (fun (n : Quest_spec.node_spec) ->
         String.lowercase_ascii (String.trim n.lane) = "micro")
       q.nodes

let is_high_risk (ctx : repo_ctx) =
  (match ctx.rc_lifecycle with
   | Some (Backpack.Prod, _) -> true
   | _ -> false)
  || List.exists
       (fun (n : Quest_spec.node_spec) ->
         let l = String.lowercase_ascii (String.trim n.lane) in
         l = "high" || l = "high-blast-radius")
       ctx.rc_quest.nodes
  || (match ctx.rc_quest.blast_radius with
      | Some br -> List.length br.br_surfaces >= 3
      | None -> false)

let is_standard_or_higher (ctx : repo_ctx) =
  is_high_risk ctx
  || (not (is_micro_quest ctx.rc_quest))
  || (match ctx.rc_lifecycle with
      | Some ((Backpack.Beta | Backpack.Prod), _) -> true
      | _ -> false)

(* ---------- text & path helpers ---------- *)

let is_word_char c =
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
  || (c >= '0' && c <= '9') || c = '_' || c = '-'

let contains_word_ci ~haystack ~word =
  let h = String.lowercase_ascii haystack in
  let w = String.lowercase_ascii (String.trim word) in
  let wn = String.length w and hn = String.length h in
  if wn = 0 || wn > hn then false
  else
    let rec matches i j = j >= wn || (h.[i + j] = w.[j] && matches i (j + 1)) in
    let rec scan i =
      if i + wn > hn then false
      else if matches i 0 then
        let left_ok = i = 0 || not (is_word_char h.[i - 1]) in
        let right_ok = i + wn = hn || not (is_word_char h.[i + wn]) in
        if left_ok && right_ok then true else scan (i + 1)
      else scan (i + 1) in
    scan 0

let check_avoided_aliases ~chapter (ctx : repo_ctx) texts =
  match ctx.rc_context with
  | None -> []
  | Some gctx ->
      let blob = String.concat "\n" texts in
      if String.trim blob = "" then []
      else
        List.concat_map
          (fun (t : Concepts.term) ->
            List.filter_map
              (fun alias ->
                let a = String.trim alias in
                if String.length a >= 3 && contains_word_ci ~haystack:blob ~word:a then
                  Some
                    (mk ~evidence:a chapter "chapter.avoided_term_alias" Minor
                       (Printf.sprintf
                          "Avoided alias %S appears in %s; use canonical term %S from context.json#chapters.terms."
                          a (chapter_id_to_string chapter) t.t_name))
                else None)
              t.t_aliases)
          gctx.terms.tc_terms

let strip_punct_path s =
  let s = String.trim s in
  let n = String.length s in
  let rec left i =
    if i < n && (s.[i] = '`' || s.[i] = '\'' || s.[i] = '"' || s.[i] = '(') then left (i + 1) else i in
  let rec right i =
    if i > 0 && (s.[i - 1] = '`' || s.[i - 1] = '\'' || s.[i - 1] = '"'
                 || s.[i - 1] = ',' || s.[i - 1] = ';' || s.[i - 1] = ')')
    then right (i - 1) else i in
  let l = left 0 and r = right n in
  if r <= l then "" else String.sub s l (r - l)

let tokenize_paths s =
  let buf = Buffer.create 32 in
  let out = ref [] in
  let flush () =
    let tok = strip_punct_path (Buffer.contents buf) in
    Buffer.clear buf;
    if tok <> "" then out := tok :: !out in
  String.iter
    (fun c ->
      if c = ' ' || c = '\t' || c = '\n' || c = '\r' || c = ',' || c = ';' then flush ()
      else Buffer.add_char buf c)
    s;
  flush ();
  List.rev !out

let is_skill_path p =
  String.starts_with ~prefix:"skills/" p
  || String.starts_with ~prefix:".agents/skills/" p
  || String.starts_with ~prefix:".claude/skills/" p
  || String.starts_with ~prefix:".pi/skills/" p

let is_code_path p =
  String.starts_with ~prefix:"src/" p || String.starts_with ~prefix:"scripts/" p

let has_skill_code_mix paths =
  let has_skill = List.exists is_skill_path paths in
  let has_code = List.exists is_code_path paths in
  has_skill && has_code

(* ---------- individual chapter checks ---------- *)

let check_shape (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  let sh_texts =
    match Option.bind q.chapters (fun c -> c.ch_shape) with
    | None -> []
    | Some sh ->
        (Option.to_list sh.sh_problem)
        @ (Option.to_list sh.sh_goal)
        @ sh.sh_success_picture in
  let alias_fs = check_avoided_aliases ~chapter:Shape ctx ([ q.title; q.tldr ] @ sh_texts) in
  let shape_fs =
    match q.chapters with
    | Some { ch_shape = Some sh; _ } when is_standard_or_higher ctx ->
        if sh.sh_problem = None && sh.sh_goal = None then
          [ mk Shape "chapter.missing_shape" Major
              "chapters.shape is present on a standard/high quest but omits both problem and goal." ]
        else []
    | _ -> [] in
  shape_fs @ alias_fs

let check_scope (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  let missing_out =
    if is_standard_or_higher ctx then
      match Option.bind q.chapters (fun c -> c.ch_scope) with
      | Some sc when sc.sc_out <> [] -> []
      | _ ->
          [ mk Scope "chapter.missing_scope_out" Major
              "Standard/high-risk quests must declare non-goals in chapters.scope.out." ]
    else [] in
  let texts =
    match Option.bind q.chapters (fun c -> c.ch_scope) with
    | Some sc -> sc.sc_in @ sc.sc_out
    | None -> [] in
  missing_out @ check_avoided_aliases ~chapter:Scope ctx texts

let check_contract (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  let missing_ct =
    if is_high_risk ctx then
      match Option.bind q.chapters (fun c -> c.ch_contract) with
      | Some ct when ct.ct_inputs <> [] || ct.ct_outputs <> [] -> []
      | _ ->
          [ mk Contract "chapter.missing_contract" Major
              "Prod / high-blast-radius quests must declare chapters.contract (inputs/outputs)." ]
    else [] in
  let texts =
    match Option.bind q.chapters (fun c -> c.ch_contract) with
    | Some ct -> ct.ct_inputs @ ct.ct_outputs @ ct.ct_error_codes
    | None -> [] in
  missing_ct @ check_avoided_aliases ~chapter:Contract ctx texts

let design_chapter_texts (ds : Quest_spec.design_chapter) =
  Option.to_list ds.ds_summary
  @ ds.ds_data_models @ ds.ds_state_machine @ ds.ds_functions
  @ List.concat_map (fun (a : Quest_spec.alternative_spec) -> [ a.alt_option; a.alt_why_rejected ]) ds.ds_alternatives
  @ List.concat_map (fun (f : Quest_spec.failure_mode_spec) -> [ f.fm_scenario; f.fm_mitigation ]) ds.ds_failure_modes

let node_chapter_texts (nc : Quest_spec.node_chapters) =
  let ct_ts =
    match nc.nc_contract with
    | Some ct -> ct.ct_inputs @ ct.ct_outputs @ ct.ct_error_codes
    | None -> [] in
  let ds_ts =
    match nc.nc_design with
    | Some ds -> design_chapter_texts ds
    | None -> [] in
  let dec_ts =
    List.concat_map
      (fun (d : Quest_spec.decision_entry) -> [ d.dc_topic; d.dc_before; d.dc_after ])
      nc.nc_decisions in
  ct_ts @ ds_ts @ dec_ts

let check_design (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  let ds_opt = Option.bind q.chapters (fun c -> c.ch_design) in
  let missing_alt =
    if is_standard_or_higher ctx then
      match ds_opt with
      | Some ds when ds.ds_alternatives <> [] -> []
      | _ ->
          [ mk Design "chapter.missing_alternatives" Major
              "Standard/high-risk quests must record at least one entry in chapters.design.alternatives_considered." ]
    else [] in
  let missing_fm =
    if is_high_risk ctx then
      match ds_opt with
      | Some ds when ds.ds_failure_modes <> [] -> []
      | _ ->
          [ mk Design "chapter.missing_failure_modes" Major
              "Prod / high-blast-radius quests must record chapters.design.failure_modes." ]
    else [] in
  let missing_rb =
    if is_high_risk ctx then
      match q.blast_radius with
      | Some { br_rollback = Some rb; _ } when String.trim rb <> "" -> []
      | _ ->
          [ mk Design "chapter.missing_rollback" Major
              "Prod / high-blast-radius quests must declare blast_radius.rollback." ]
    else [] in
  let texts = match ds_opt with None -> [] | Some ds -> design_chapter_texts ds in
  missing_alt @ missing_fm @ missing_rb @ check_avoided_aliases ~chapter:Design ctx texts

let check_decisions (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  let decs = match q.chapters with Some c -> c.ch_decisions | None -> [] in
  let texts =
    List.concat_map
      (fun (d : Quest_spec.decision_entry) -> [ d.dc_topic; d.dc_before; d.dc_after ])
      decs in
  check_avoided_aliases ~chapter:Decisions ctx texts

let check_red_chair (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  match Option.bind q.chapters (fun c -> c.ch_red_chair) with
  | None -> []
  | Some rc ->
      let unresolved =
        List.filter_map
          (fun (f : Quest_spec.red_chair_finding) ->
            if f.rc_disposition = "open" then
              match f.rc_severity with
              | "critical" ->
                  Some
                    (mk ~evidence:f.rc_id Red_chair "chapter.unresolved_red_chair" Critical
                       (Printf.sprintf "Open critical red_chair finding %s: %s" f.rc_id f.rc_claim))
              | "major" ->
                  Some
                    (mk ~evidence:f.rc_id Red_chair "chapter.unresolved_red_chair" Major
                       (Printf.sprintf "Open major red_chair finding %s: %s" f.rc_id f.rc_claim))
              | _ -> None
            else None)
          rc.rc_findings in
      let open_qs =
        List.map
          (fun (oq : Quest_spec.open_question) ->
            mk ~evidence:oq.oq_owner Red_chair "chapter.open_questions" Major
              (Printf.sprintf "Unresolved open question (owner: %s): %s" oq.oq_owner oq.oq_question))
          rc.rc_open_questions in
      let stale_cites =
        match ctx.rc_context with
        | None -> []
        | Some gctx ->
            let stale_ids = Governance.stale_context_claims ~today:ctx.rc_today gctx in
            List.filter_map
              (fun cid ->
                if List.mem cid stale_ids then
                  Some
                    (mk ~evidence:cid Red_chair "chapter.stale_context_claim" Major
                       (Printf.sprintf
                          "Cited context.json claim %S is older than the 90-day refresh window; re-check and update its checked date."
                          cid))
                else None)
              rc.rc_context_citations in
      let unknown_craft =
        match Option.bind ctx.rc_context (fun g -> g.Governance.craft) with
        | None -> []
        | Some crc ->
            let valid_ids = List.map (fun (r : Governance.craft_rule) -> r.cr_id) crc.crc_rules in
            List.filter_map
              (fun (f : Quest_spec.red_chair_finding) ->
                if String.starts_with ~prefix:"craft." f.rc_rule_id
                   && not (List.mem f.rc_rule_id valid_ids)
                then
                  Some
                    (mk ~evidence:f.rc_rule_id Red_chair "chapter.unknown_craft_rule_id" Minor
                       (Printf.sprintf
                          "red_chair finding %s cites %S which is not defined in context.json#chapters.craft."
                          f.rc_id f.rc_rule_id))
                else None)
              rc.rc_findings in
      unresolved @ open_qs @ stale_cites @ unknown_craft

let is_path_like_token p =
  String.contains p '/' || String.contains p '.'

let path_subsystem p =
  match String.index_opt p '/' with
  | Some i when i > 0 -> Some (String.sub p 0 i)
  | _ -> None

let fanout_metrics paths =
  let ptoks =
    List.filter is_path_like_token paths
    |> List.sort_uniq String.compare in
  let subs =
    List.filter_map path_subsystem ptoks
    |> List.sort_uniq String.compare in
  (List.length ptoks, List.length subs)

let is_high_fanout_output paths =
  let (n_paths, n_subs) = fanout_metrics paths in
  n_paths > 8 && n_subs > 2

let check_nodes (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  let mix_fs =
    List.filter_map
      (fun (n : Quest_spec.node_spec) ->
        let paths = tokenize_paths n.output in
        if has_skill_code_mix paths then
          Some
            (mk ~evidence:n.id Nodes "chapter.skill_node_mixed" Major
               (Printf.sprintf
                  "Node %s mixes skill paths (skills/) and code paths (src/|scripts/) in output; isolate skill updates in their own node (step 6.6)."
                  n.id))
        else None)
      q.nodes in
  let fanout_fs =
    List.filter_map
      (fun (n : Quest_spec.node_spec) ->
        if n.kind <> Store.Code then None
        else
          let paths = tokenize_paths n.output in
          if is_high_fanout_output paths then
            let (n_paths, n_subs) = fanout_metrics paths in
            Some
              (mk ~evidence:n.id Nodes "chapter.node_fanout_large" Minor
                 (Printf.sprintf
                    "Code node %s spans %d output path patterns across %d top-level subsystems; consider splitting into smaller nodes to avoid context_bloat and grade cycle_outlier."
                    n.id n_paths n_subs))
          else None)
      q.nodes in
  let alias_fs =
    check_avoided_aliases ~chapter:Nodes ctx
      (List.concat_map
         (fun (n : Quest_spec.node_spec) ->
           let ch_ts = match n.chapters with Some nc -> node_chapter_texts nc | None -> [] in
           [ n.title; n.intent ] @ n.notes @ ch_ts)
         q.nodes) in
  mix_fs @ fanout_fs @ alias_fs

(* ---------- chapter registry & runners ---------- *)

let chapter_specs =
  [
    { cs_id = Shape; cs_title = "Shape"; cs_check = check_shape };
    { cs_id = Scope; cs_title = "Scope"; cs_check = check_scope };
    { cs_id = Contract; cs_title = "Contract"; cs_check = check_contract };
    { cs_id = Design; cs_title = "Design"; cs_check = check_design };
    { cs_id = Decisions; cs_title = "Decisions"; cs_check = check_decisions };
    { cs_id = Red_chair; cs_title = "Red chair"; cs_check = check_red_chair };
    { cs_id = Nodes; cs_title = "Nodes"; cs_check = check_nodes };
  ]

let check_chapter ~chapter_id ctx =
  match List.find_opt (fun s -> s.cs_id = chapter_id) chapter_specs with
  | Some spec -> spec.cs_check ctx
  | None -> []

let check_quest ?chapter ctx =
  match chapter with
  | Some cid -> check_chapter ~chapter_id:cid ctx
  | None -> List.concat_map (fun spec -> spec.cs_check ctx) chapter_specs

(* 0-token deterministic pre-grade filter wired into `handoff`.
   Flags only concrete blocking defects that would waste a cold LLM grade:
   (1) mixing skills/ and src/|scripts/ in one commit (step 6.6);
   (2) unresolved critical red_chair findings on the quest. *)
let check_pre_grade ~changed_files ~node_spec ~ctx =
  let mix_fs =
    if has_skill_code_mix changed_files then
      [ mk ~evidence:node_spec.Quest_spec.id Nodes "chapter.skill_node_mixed" Major
          (Printf.sprintf
             "Commit for %s mixes skill files (skills/) with code files (src/|scripts/); split skill updates into their own node (step 6.6)."
             node_spec.id) ]
    else [] in
  let crit_rc =
    check_red_chair ctx
    |> List.filter (fun f -> f.f_rule_id = "chapter.unresolved_red_chair" && f.f_severity = Critical) in
  mix_fs @ crit_rc

(* ---------- summaries & renderers ---------- *)

let has_blocking findings = List.exists (fun f -> is_blocking f.f_severity) findings

let counts findings =
  List.fold_left
    (fun (c, m, mi) f ->
      match f.f_severity with
      | Critical -> (c + 1, m, mi)
      | Major -> (c, m + 1, mi)
      | Minor -> (c, m, mi + 1))
    (0, 0, 0) findings

let finding_to_json f =
  let base = [
    ("chapter", `String (chapter_id_to_string f.f_chapter));
    ("rule_id", `String f.f_rule_id);
    ("severity", `String (severity_to_string f.f_severity));
    ("message", `String f.f_message);
  ] in
  let ev = match f.f_evidence with Some e -> [ ("evidence", `String e) ] | None -> [] in
  `Assoc (base @ ev)

let render_json ~quest ~chapter_opt ~lifecycle findings =
  let (c, m, mi) = counts findings in
  let lc_json =
    match lifecycle with
    | Some (lc, src) ->
        [ ("lifecycle", `String (Backpack.lifecycle_to_string lc));
          ("lifecycle_source", `String (Quest_spec.lifecycle_source_to_string src)) ]
    | None ->
        [ ("lifecycle", `Null); ("lifecycle_source", `Null) ] in
  `Assoc ([
    ("ok", `Bool (not (has_blocking findings)));
    ("quest", `String quest);
    ("chapter", (match chapter_opt with Some cid -> `String (chapter_id_to_string cid) | None -> `Null));
  ] @ lc_json @ [
    ("counts", `Assoc [ ("critical", `Int c); ("major", `Int m); ("minor", `Int mi) ]);
    ("findings", `List (List.map finding_to_json findings));
  ])

let render_table ~quest ~chapter_opt ~lifecycle findings =
  let (c, m, mi) = counts findings in
  let buf = Buffer.create 256 in
  let scope_s =
    match chapter_opt with
    | Some cid -> "chapter=" ^ chapter_id_to_string cid
    | None -> "all chapters" in
  let lc_s =
    match lifecycle with
    | Some (lc, src) ->
        Printf.sprintf "%s (%s)"
          (Backpack.lifecycle_to_string lc)
          (Quest_spec.lifecycle_source_to_string src)
    | None -> "unset" in
  Printf.bprintf buf "bp3 q check %s (%s, lifecycle=%s): %s (critical=%d major=%d minor=%d)\n"
    quest scope_s lc_s
    (if has_blocking findings then "FAIL" else "OK") c m mi;
  List.iter
    (fun f ->
      let ev = match f.f_evidence with Some e -> " [" ^ e ^ "]" | None -> "" in
      Printf.bprintf buf "  [%s] %s (%s)%s: %s\n"
        (severity_to_string f.f_severity)
        f.f_rule_id
        (chapter_id_to_string f.f_chapter)
        ev f.f_message)
    findings;
  Buffer.contents buf
