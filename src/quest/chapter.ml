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
  rc_domains : Backpack.domain list;
  rc_context : Context_spec.t option;
  rc_quest : Quest_spec.t;
  rc_bp3_in_bp3 : bool;
  rc_map_owns : string list;
  rc_landed_nodes : string list;
  rc_file_exists : (string -> bool) option;
  rc_map_has_preflight : (string -> bool) option;
  rc_resolve_dep : (string -> Dep_ref.target_status Dep_ref.resolution) option;
  rc_execution_gates : (string * string option) option;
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
  let ns = Quest_spec.nodes q in
  ns <> []
  && List.for_all
       (fun (n : Quest_spec.node_spec) ->
         String.lowercase_ascii (String.trim n.lane) = "micro")
       ns

let is_high_risk (ctx : repo_ctx) =
  (match ctx.rc_lifecycle with
   | Some (Backpack.Prod, _) -> true
   | _ -> false)
  || List.exists
       (fun (n : Quest_spec.node_spec) ->
         let l = String.lowercase_ascii (String.trim n.lane) in
         l = "high" || l = "high-blast-radius")
       (Quest_spec.nodes ctx.rc_quest)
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

let strip_code_and_slash_cmds s =
  let n = String.length s in
  let buf = Buffer.create n in
  let rec go i in_code =
    if i >= n then ()
    else if s.[i] = '`' then (
      Buffer.add_char buf ' ';
      go (i + 1) (not in_code))
    else if in_code then
      go (i + 1) true
    else if s.[i] = '/' && (i = 0 || not (is_word_char s.[i - 1]))
            && i + 1 < n && is_word_char s.[i + 1] then (
      let rec skip_tok j =
        if j < n && (is_word_char s.[j] || s.[j] = '-' || s.[j] = '/') then skip_tok (j + 1)
        else j in
      Buffer.add_char buf ' ';
      go (skip_tok (i + 1)) false)
    else (
      Buffer.add_char buf s.[i];
      go (i + 1) false)
  in
  go 0 false;
  Buffer.contents buf

let check_avoided_aliases ~chapter (ctx : repo_ctx) texts =
  match ctx.rc_context with
  | None -> []
  | Some gctx ->
      let blob = strip_code_and_slash_cmds (String.concat "\n" texts) in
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

let rec strip_dot_slash p =
  if String.starts_with ~prefix:"./" p then
    strip_dot_slash (String.sub p 2 (String.length p - 2))
  else p

let is_skill_path p =
  String.starts_with ~prefix:"skills/" p
  || String.starts_with ~prefix:".agents/skills/" p
  || String.starts_with ~prefix:".claude/skills/" p
  || String.starts_with ~prefix:".pi/skills/" p

let is_code_path p =
  String.starts_with ~prefix:"src/" p || String.starts_with ~prefix:"scripts/" p

let has_skill_code_mix ~bp3_in_bp3 paths =
  let norm = List.map strip_dot_slash paths in
  let has_skill = List.exists is_skill_path norm in
  let has_code =
    List.exists
      (fun p -> is_code_path p && not (bp3_in_bp3 && p = "src/skills/skills.ml"))
      norm in
  has_skill && has_code

(* ---------- individual chapter checks ---------- *)

let is_forward_only_quest (q : Quest_spec.t) =
  q.status <> Some "landed" && q.status <> Some "canceled"

let is_safe_repo_rel_path p =
  let s = String.trim p in
  if s = "" || s.[0] = '/' then false
  else
    let norm = strip_dot_slash s in
    norm <> ""
    && norm.[0] <> '/'
    && not
         (List.exists
            (fun seg -> seg = "" || seg = "." || seg = "..")
            (String.split_on_char '/' norm))

let is_http_url s =
  String.starts_with ~prefix:"https://" s || String.starts_with ~prefix:"http://" s

let valid_sota_source (ctx : repo_ctx) src =
  let s = String.trim src in
  if s = "" then false
  else if is_http_url s then true
  else
    match Option.bind ctx.rc_context (fun g -> g.Context_spec.claims) with
    | Some cc -> List.exists (fun (c : Context_spec.claim) -> c.cl_id = s) cc.cc_claims
    | None -> String.contains s '.' && Context_spec.valid_dotted_slug s

let check_preflight_research (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  if not (is_forward_only_quest q) then []
  else
    match Option.bind q.chapters.ch_shape (fun sh -> sh.sh_preflight_research) with
    | None ->
        [ mk Shape "chapter.missing_preflight_research" Major
            "Non-landed quest must declare chapters.shape.preflight_research (mode: full or waived)." ]
    | Some (Quest_spec.Preflight_waived { pf_reason; pf_from_map }) ->
        let ns = Quest_spec.nodes q in
        let ok_micro =
          List.length ns <= 2
          && List.for_all
               (fun (n : Quest_spec.node_spec) ->
                 String.lowercase_ascii (String.trim n.lane) = "micro" || n.kind = Store.Direct)
               ns in
        let ok_map =
          match pf_from_map with
          | None -> false
          | Some map_slug ->
              (match ctx.rc_map_has_preflight with
               | Some pred -> pred map_slug
               | None -> true) in
        if String.trim pf_reason <> "" && (ok_micro || ok_map) then []
        else
          [ mk ~evidence:(Option.value pf_from_map ~default:"waived")
              Shape "chapter.invalid_preflight_waiver" Major
              "chapters.shape.preflight_research mode=waived is allowed only for <=2 micro/direct nodes or via from_map referencing a map with full preflight_research." ]
    | Some (Quest_spec.Preflight_full { pf_summary = _; pf_files_read; pf_sota_refs; pf_constraints_challenged = _ }) ->
        let file_fs =
          List.filter_map
            (fun raw_p ->
              let p = String.trim raw_p in
              if not (is_safe_repo_rel_path p) then
                Some
                  (mk ~evidence:p Shape "chapter.invalid_preflight_research" Major
                     (Printf.sprintf "preflight_research.files_read path must be a safe repo-relative path: %s" p))
              else
                let rel = strip_dot_slash p in
                match ctx.rc_file_exists with
                | Some exists_fn when not (exists_fn rel) ->
                    Some
                      (mk ~evidence:p Shape "chapter.invalid_preflight_research" Major
                         (Printf.sprintf "preflight_research.files_read path does not exist in repo: %s" p))
                | _ -> None)
            pf_files_read in
        let sota_fs =
          List.filter_map
            (fun (r : Quest_spec.sota_ref) ->
              if valid_sota_source ctx r.sr_source then None
              else
                Some
                  (mk ~evidence:r.sr_source Shape "chapter.invalid_preflight_research" Major
                     (Printf.sprintf
                        "preflight_research.sota_refs source must be an http(s) URL or a valid context.json claim ID: %s"
                        r.sr_source)))
            pf_sota_refs in
        file_fs @ sota_fs

let check_shape_red_ink_dims (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  if not (is_forward_only_quest q && is_standard_or_higher ctx) then []
  else
    match q.chapters.ch_shape with
    | Some sh when sh.sh_demo <> [] -> []
    | _ ->
        [ mk ~evidence:"chapters.shape.demo" Shape "chapter.missing_red_ink_dimensions" Major
            "Standard/high-risk non-landed quests must declare chapters.shape.demo[] for 1:1 /red-ink dimension alignment." ]

let check_design_red_ink_dims (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  if not (is_forward_only_quest q && is_standard_or_higher ctx) then []
  else
    let missing =
      match q.chapters.ch_design with
      | None -> [ "layout"; "names"; "concepts" ]
      | Some ds ->
          List.filter_map Fun.id
            [ (if ds.ds_layout = [] then Some "layout" else None);
              (if ds.ds_names = [] then Some "names" else None);
              (if ds.ds_concepts = [] then Some "concepts" else None) ] in
    match missing with
    | [] -> []
    | xs ->
        [ mk ~evidence:(String.concat "," xs) Design "chapter.missing_red_ink_dimensions" Major
            (Printf.sprintf
               "Standard/high-risk non-landed quests must declare chapters.design.{%s} for 1:1 /red-ink dimension alignment."
               (String.concat ", " xs)) ]

let check_red_ink_dimensions (ctx : repo_ctx) =
  check_shape_red_ink_dims ctx @ check_design_red_ink_dims ctx

let check_shape (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  let sh_texts =
    match q.chapters.ch_shape with
    | None -> []
    | Some sh ->
        (Option.to_list sh.sh_problem)
        @ (Option.to_list sh.sh_goal)
        @ sh.sh_demo
        @ sh.sh_success_picture in
  let alias_fs = check_avoided_aliases ~chapter:Shape ctx ([ q.title; q.tldr ] @ sh_texts) in
  let shape_fs =
    match q.chapters.ch_shape with
    | Some sh when is_standard_or_higher ctx ->
        if sh.sh_problem = None && sh.sh_goal = None then
          [ mk Shape "chapter.missing_shape" Major
              "chapters.shape is present on a standard/high quest but omits both problem and goal." ]
        else []
    | _ -> [] in
  shape_fs @ check_preflight_research ctx @ check_shape_red_ink_dims ctx @ alias_fs

let check_depends_on (ctx : repo_ctx) =
  match ctx.rc_resolve_dep with
  | None -> []
  | Some resolve ->
      List.filter_map
        (fun dep ->
          match resolve dep with
          | Dep_ref.Resolved Dep_ref.Target_landed -> None
          | Dep_ref.Resolved (Dep_ref.Target_unlanded st) ->
              Some
                (mk ~evidence:dep Scope "chapter.dep_unlanded" Minor
                   (Printf.sprintf "Quest depends on unlanded target %s (%s)." dep st))
          | Dep_ref.Resolved Dep_ref.Target_canceled ->
              Some
                (mk ~evidence:dep Scope "chapter.dep_canceled" Minor
                   (Printf.sprintf "Quest depends on canceled target %s." dep))
          | Dep_ref.Missing_repo repo ->
              Some
                (mk ~evidence:dep Scope "chapter.dep_missing_repo" Major
                   (Printf.sprintf
                      "Quest depends on unregistered repo %s (via %s); register with bp3 repo add."
                      repo dep))
          | Dep_ref.Missing_repo_path { repo; root_path } ->
              Some
                (mk ~evidence:dep Scope "chapter.dep_missing_repo_path" Major
                   (Printf.sprintf
                      "Quest depends on repo %s whose registered path does not exist: %s."
                      repo root_path))
          | Dep_ref.Unknown_target ->
              Some
                (mk ~evidence:dep Scope "chapter.dep_unknown_target" Major
                   (Printf.sprintf "Quest depends on unknown target %s." dep))
          | Dep_ref.Ambiguous_target ->
              Some
                (mk ~evidence:dep Scope "chapter.dep_ambiguous_target" Major
                   (Printf.sprintf
                      "Quest dependency %s matches both a quest and a map in the target repo."
                      dep)))
        ctx.rc_quest.depends_on

let check_scope (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  let missing_out =
    if is_standard_or_higher ctx then
      match q.chapters.ch_scope with
      | Some sc when sc.sc_out <> [] -> []
      | _ ->
          [ mk Scope "chapter.missing_scope_out" Major
              "Standard/high-risk quests must declare non-goals in chapters.scope.out." ]
    else [] in
  let texts =
    match q.chapters.ch_scope with
    | Some sc -> sc.sc_in @ sc.sc_out
    | None -> [] in
  missing_out @ check_depends_on ctx @ check_avoided_aliases ~chapter:Scope ctx texts

let all_contracts (q : Quest_spec.t) : Quest_spec.contract_chapter list =
  Option.to_list q.chapters.ch_contract
  @ List.filter_map
      (fun (n : Quest_spec.node_spec) ->
        Option.bind n.chapters (fun nc -> nc.Quest_spec.nc_contract))
      (Quest_spec.nodes q)

let is_domain_contract_gated (ctx : repo_ctx) =
  ctx.rc_domains <> []
  && is_forward_only_quest ctx.rc_quest
  && not (is_micro_quest ctx.rc_quest)

let is_failure_modes_gated (ctx : repo_ctx) =
  (List.mem Backpack.Web_automation ctx.rc_domains
   || List.mem Backpack.Rich_web_ui ctx.rc_domains)
  && is_forward_only_quest ctx.rc_quest
  && not (is_micro_quest ctx.rc_quest)

let is_ui_wireframe_gated (ctx : repo_ctx) =
  List.mem Backpack.Rich_web_ui ctx.rc_domains
  && is_forward_only_quest ctx.rc_quest
  && not (is_micro_quest ctx.rc_quest)

let has_ascii_diagram (ds_opt : Quest_spec.design_chapter option) =
  match ds_opt with
  | Some ds ->
      List.exists
        (fun (d : Quest_spec.diagram_spec) ->
          d.dg_format = "ascii"
          && List.exists (fun l -> String.trim l <> "") d.dg_lines)
        ds.ds_diagrams
  | None -> false

let check_contract (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  let contracts = all_contracts q in
  let has_io =
    List.exists
      (fun (ct : Quest_spec.contract_chapter) ->
        ct.ct_inputs <> [] || ct.ct_outputs <> [])
      contracts in
  let has_err_codes =
    List.exists
      (fun (ct : Quest_spec.contract_chapter) -> ct.ct_error_codes <> [])
      contracts in
  let missing_ct =
    if is_high_risk ctx then
      if has_io then []
      else
        [ mk Contract "chapter.missing_contract" Major
            "Prod / high-blast-radius quests must declare chapters.contract (inputs/outputs)." ]
    else if is_domain_contract_gated ctx then
      if has_io then []
      else
        [ mk Contract "chapter.missing_contract" Major
            "Forward-only non-micro domain quests must declare chapters.contract (or node.chapters[].contract) inputs/outputs even in alpha." ]
    else [] in
  let missing_err =
    if is_domain_contract_gated ctx && not has_err_codes then
      [ mk Contract "domain.missing_error_codes" Major
          "Forward-only non-micro domain quests must declare error_codes (HTTP status / E_* codes) in chapters.contract or node.chapters[].contract." ]
    else [] in
  let texts =
    match q.chapters.ch_contract with
    | Some ct -> ct.ct_inputs @ ct.ct_outputs @ ct.ct_error_codes
    | None -> [] in
  missing_ct @ missing_err @ check_avoided_aliases ~chapter:Contract ctx texts

let design_chapter_texts (ds : Quest_spec.design_chapter) =
  Option.to_list ds.ds_summary
  @ ds.ds_data_models @ ds.ds_state_machine @ ds.ds_functions
  @ ds.ds_layout @ ds.ds_names @ ds.ds_concepts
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

let check_blueprint_radii (q : Quest_spec.t) =
  match Quest_spec.quest_pin q.chapters with
  | None -> []
  | Some _ ->
      Quest_spec.blueprint_scopes q |> List.concat_map (fun scope ->
        Blueprint.missing_axes scope |> List.map (fun axis ->
          mk Design ("chapter.missing_" ^ axis) Major
            (Printf.sprintf "%s: assess %s on this node or in the quest design."
               scope.Blueprint.node_id axis)))

let check_design (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  let ds_opt = q.chapters.ch_design in
  let missing_alt =
    if is_standard_or_higher ctx then
      match ds_opt with
      | Some ds when ds.ds_alternatives <> [] -> []
      | _ ->
          [ mk Design "chapter.missing_alternatives" Major
              "Standard/high-risk quests must record at least one entry in chapters.design.alternatives_considered." ]
    else [] in
  let missing_fm =
    if is_high_risk ctx || is_failure_modes_gated ctx then
      match ds_opt with
      | Some ds when ds.ds_failure_modes <> [] -> []
      | _ ->
          [ mk Design "chapter.missing_failure_modes" Major
              "Prod / high-blast-radius / web-automation / rich-web-ui quests must record chapters.design.failure_modes." ]
    else [] in
  let missing_ui_wireframe =
    if is_ui_wireframe_gated ctx && not (has_ascii_diagram ds_opt) then
      [ mk Design "domain.missing_ui_wireframe" Major
          "Forward-only non-micro rich-web-ui quests must include at least one non-blank ASCII UI wireframe in chapters.design.diagrams[] (format=\"ascii\")." ]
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
  check_blueprint_radii q @ missing_alt @ missing_fm @ missing_ui_wireframe @ missing_rb @ check_design_red_ink_dims ctx @ check_avoided_aliases ~chapter:Design ctx texts

let check_decisions (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  let decs = q.chapters.ch_decisions in
  let texts =
    List.concat_map
      (fun (d : Quest_spec.decision_entry) -> [ d.dc_topic; d.dc_before; d.dc_after ])
      decs in
  check_avoided_aliases ~chapter:Decisions ctx texts

let check_red_chair (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  match q.chapters.ch_red_chair with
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
            let stale_ids = Context_spec.stale_context_claims ~today:ctx.rc_today gctx in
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
        match Option.bind ctx.rc_context (fun g -> g.Context_spec.craft) with
        | None -> []
        | Some crc ->
            let valid_ids = List.map (fun (r : Context_spec.craft_rule) -> r.cr_id) crc.crc_rules in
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
  n_paths > 8 && n_subs >= 2

let is_all_digits s =
  s <> "" && String.for_all (fun c -> c >= '0' && c <= '9') s

let split_name_tokens raw =
  raw
  |> String.lowercase_ascii
  |> String.map (fun c -> if c = '.' || c = '-' || c = '_' then ' ' else c)
  |> String.split_on_char ' '
  |> List.filter (fun s -> s <> "")

let placeholder_node_stems =
  [ "node"; "sub"; "step"; "task"; "part"; "item"; "work"; "misc"; "todo"; "exp"; "n"; "t"; "p" ]

let is_placeholder_token tok =
  List.mem tok placeholder_node_stems
  || (String.length tok >= 2
      && (tok.[0] = 'n' || tok.[0] = 't' || tok.[0] = 'p')
      && is_all_digits (String.sub tok 1 (String.length tok - 1)))

let is_vague_name_str raw =
  let non_num =
    split_name_tokens raw |> List.filter (fun tok -> not (is_all_digits tok)) in
  non_num = [] || List.for_all is_placeholder_token non_num

let check_node_tldr (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  if not (is_forward_only_quest q) then []
  else
    List.filter_map
      (fun (n : Quest_spec.node_spec) ->
        match n.tldr with
        | None ->
            Some
              (mk ~evidence:n.id Nodes "chapter.missing_node_tldr" Major
                 (Printf.sprintf "Node %s must declare a single-line tldr (20..160 chars)." n.id))
        | Some raw ->
            if String.contains raw '\n' || String.contains raw '\r' then
              Some
                (mk ~evidence:n.id Nodes "chapter.missing_node_tldr" Major
                   (Printf.sprintf "Node %s tldr must be a single line without newlines." n.id))
            else
              let t = String.trim raw in
              let len = String.length t in
              let norm s = String.lowercase_ascii (String.trim s) in
              if len < 20 || len > 160 then
                Some
                  (mk ~evidence:n.id Nodes "chapter.missing_node_tldr" Major
                     (Printf.sprintf "Node %s tldr must be 20..160 chars (got %d)." n.id len))
              else if norm t = norm n.title || norm t = norm n.id then
                Some
                  (mk ~evidence:n.id Nodes "chapter.missing_node_tldr" Major
                     (Printf.sprintf "Node %s tldr must summarize the node, not duplicate its title or id." n.id))
              else None)
      (Quest_spec.nodes q)

let check_node_name (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  if not (is_forward_only_quest q) then []
  else
    List.filter_map
      (fun (n : Quest_spec.node_spec) ->
        if is_vague_name_str n.node || is_vague_name_str n.id then
          Some
            (mk ~evidence:n.id Nodes "chapter.vague_node_name" Major
               (Printf.sprintf
                  "Node %s (%s) uses a vague placeholder name; use a concrete descriptive domain name (e.g. parser.1 / node-parser-1-json-decoder)."
                  n.id n.node))
        else None)
      (Quest_spec.nodes q)

let contains_substr_ci ~haystack ~needle =
  let h = String.lowercase_ascii haystack in
  let n = String.lowercase_ascii needle in
  let hn = String.length h and nn = String.length n in
  if nn = 0 then true
  else if nn > hn then false
  else
    let rec matches i j = j >= nn || (h.[i + j] = n.[j] && matches i (j + 1)) in
    let rec scan i =
      if i + nn > hn then false
      else if matches i 0 then true
      else scan (i + 1) in
    scan 0

let is_skill_md_path p =
  match String.split_on_char '/' (strip_dot_slash p) with
  | [ "skills"; name; "SKILL.md" ] when name <> "" -> true
  | _ -> false

let is_skill_wiring_path p =
  let base = Filename.basename (strip_dot_slash p) in
  base = "skills.ml" || base = "dune"

let mentions_skills_install (n : Quest_spec.node_spec) =
  let pb = n.acceptance.prove_by in
  contains_substr_ci ~haystack:n.acceptance.done_when ~needle:"skills install"
  || List.exists
       (fun s -> contains_substr_ci ~haystack:s ~needle:"skills install")
       (pb.pb_cmds @ pb.pb_checks)

let ancestors_of (ns : Quest_spec.node_spec list) (start_id : string) : (string, bool) Hashtbl.t =
  let deps_tbl = Hashtbl.create (List.length ns) in
  List.iter
    (fun (n : Quest_spec.node_spec) ->
      Hashtbl.replace deps_tbl (Store.canon_node_id n.id)
        (List.map Store.canon_node_id n.depends_on))
    ns;
  let start_cid = Store.canon_node_id start_id in
  let visited = Hashtbl.create (List.length ns) in
  let rec dfs stack =
    match stack with
    | [] -> ()
    | cid :: rest ->
        let deps = Option.value (Hashtbl.find_opt deps_tbl cid) ~default:[] in
        let next =
          List.filter
            (fun d ->
              if d = start_cid || Hashtbl.mem visited d then false
              else (Hashtbl.replace visited d true; true))
            deps in
        dfs (next @ rest) in
  dfs [ start_cid ];
  visited

let normalize_spaces s =
  let n = String.length s in
  let buf = Buffer.create n in
  let rec go i prev_sp =
    if i >= n then ()
    else
      match s.[i] with
      | ' ' | '\t' | '\n' | '\r' ->
          if not prev_sp then Buffer.add_char buf ' ';
          go (i + 1) true
      | c ->
          Buffer.add_char buf c;
          go (i + 1) false in
  go 0 true;
  String.trim (Buffer.contents buf)

let pre_code_owner_signoff_phrases = [
  "require owner agreement";
  "requires owner agreement";
  "require owner approval";
  "requires owner approval";
  "require owner signoff";
  "requires owner signoff";
  "require owner sign-off";
  "requires owner sign-off";
  "require owner confirmation";
  "requires owner confirmation";
  "require explicit owner";
  "requires explicit owner";
  "require human signoff";
  "requires human signoff";
  "require human sign-off";
  "requires human sign-off";
  "require human approval";
  "requires human approval";
  "get owner agreement";
  "get owner approval";
  "get owner signoff";
  "get owner sign-off";
  "get owner confirmation";
  "need owner agreement";
  "needs owner agreement";
  "need owner approval";
  "needs owner approval";
  "need owner signoff";
  "needs owner signoff";
  "need owner sign-off";
  "needs owner sign-off";
  "await owner agreement";
  "await owner approval";
  "await owner signoff";
  "await owner sign-off";
  "awaiting owner agreement";
  "awaiting owner approval";
  "awaiting owner signoff";
  "awaiting owner sign-off";
  "wait for owner agreement";
  "wait for owner approval";
  "wait for owner signoff";
  "wait for owner sign-off";
  "owner must approve";
  "owner must agree";
  "owner must sign off";
  "owner must sign-off";
  "owner must confirm";
  "owner approval before";
  "owner agreement before";
  "owner signoff before";
  "owner sign-off before";
  "owner sign off before";
  "human approval before";
  "human signoff before";
  "human sign-off before";
  "confirm with owner before";
  "confirm with the owner before";
  "sign-off from owner before";
  "signoff from owner before";
  "sign off from owner before";
  "approval from owner before";
]

let matches_pre_code_owner_signoff_phrase prose =
  let norm = normalize_spaces prose in
  if norm = "" then false
  else
    List.exists
      (fun phrase -> contains_word_ci ~haystack:norm ~word:phrase)
      pre_code_owner_signoff_phrases

let check_embedded_owner_signoff (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  if not (is_forward_only_quest q) then []
  else
    let ns = Quest_spec.nodes q in
    let kind_tbl = Hashtbl.create (List.length ns) in
    List.iter
      (fun (n : Quest_spec.node_spec) ->
        Hashtbl.replace kind_tbl (Store.canon_node_id n.id) n.kind)
      ns;
    List.filter_map
      (fun (n : Quest_spec.node_spec) ->
        if n.kind <> Store.Code then None
        else
          let up = ancestors_of ns n.id in
          let has_gate_ancestor =
            Hashtbl.fold
              (fun anc _ acc ->
                acc
                || match Hashtbl.find_opt kind_tbl anc with
                   | Some (Store.Human_gate | Store.Human_actor) -> true
                   | _ -> false)
              up false in
          if has_gate_ancestor then None
          else
            let prose =
              strip_code_and_slash_cmds
                (String.concat "\n" ([ n.intent ] @ Option.to_list n.tldr @ n.notes)) in
            if matches_pre_code_owner_signoff_phrase prose then
              Some
                (mk ~evidence:n.id Nodes "chapter.embedded_owner_signoff" Minor
                   (Printf.sprintf
                      "Code node %s embeds a pre-code owner signoff requirement in prose without an upstream human-gate or human-actor dependency; lift the signoff into a dedicated gate node so Warden counts it under planned_gates."
                      n.id))
            else None)
      ns

let check_split_skill_wiring (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  if not (is_forward_only_quest q) then []
  else
    let ns = Quest_spec.nodes q in
    let wiring_tbl = Hashtbl.create (List.length ns) in
    List.iter
      (fun (n : Quest_spec.node_spec) ->
        let cid = Store.canon_node_id n.id in
        let paths = tokenize_paths n.output in
        Hashtbl.replace wiring_tbl cid (List.exists is_skill_wiring_path paths))
      ns;
    let has_wiring cid = Option.value (Hashtbl.find_opt wiring_tbl cid) ~default:false in
    List.filter_map
      (fun (n : Quest_spec.node_spec) ->
        let paths = tokenize_paths n.output in
        if List.exists is_skill_md_path paths && mentions_skills_install n then
          let cid = Store.canon_node_id n.id in
          let up = ancestors_of ns n.id in
          let upstream_has_wiring =
            Hashtbl.fold (fun anc _ acc -> acc || has_wiring anc) up false in
          if has_wiring cid || upstream_has_wiring then None
          else
            let downstream_wiring_nodes =
              List.filter_map
                (fun (m : Quest_spec.node_spec) ->
                  let m_cid = Store.canon_node_id m.id in
                  if m_cid <> cid && (not (Hashtbl.mem up m_cid)) && has_wiring m_cid then
                    Some m.id
                  else None)
                ns in
            match downstream_wiring_nodes with
            | [] -> None
            | holders ->
                Some
                  (mk ~evidence:n.id Nodes "chapter.split_skill_wiring" Minor
                     (Printf.sprintf
                        "Node %s outputs a SKILL.md and tests 'skills install' in acceptance, but skills.ml/dune wiring is deferred to downstream node(s): %s. Move wiring into %s or an upstream dependency."
                        n.id (String.concat ", " holders) n.id))
        else None)
      ns

let check_prove_by (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  if not (is_forward_only_quest q) then []
  else
    List.concat_map
      (fun (n : Quest_spec.node_spec) ->
        let pb = n.acceptance.prove_by in
        let legacy_fs =
          if pb.pb_legacy then
            [ mk ~evidence:n.id Nodes "chapter.legacy_prove_by" Major
                (Printf.sprintf
                   "Node %s uses legacy string-array acceptance.prove_by; migrate to structured {\"cmds\": [...], \"checks\": [...]} so shell commands and LLM/human checks stay separate."
                   n.id) ]
          else [] in
        let cmd_fs =
          if n.kind <> Store.Code then []
          else
            let bad_syntax =
              List.filter_map
                (fun cmd ->
                  let trimmed = String.trim cmd in
                  let bad =
                    trimmed = ""
                    || String.contains cmd '\n'
                    || String.contains cmd '\r'
                    || cmd <> trimmed in
                  if bad then
                    Some
                      (mk ~evidence:(Printf.sprintf "%s:%s" n.id cmd) Nodes
                         "chapter.invalid_prove_by_cmd" Major
                         (Printf.sprintf
                            "Code node %s has malformed prove_by.cmds entry %S (must be a non-blank single-line command with no leading/trailing whitespace)."
                            n.id cmd))
                  else None)
                pb.pb_cmds in
            let dup_fs =
              List.map
                (fun cmd ->
                  mk ~evidence:(Printf.sprintf "%s:%s" n.id cmd) Nodes
                    "chapter.invalid_prove_by_cmd" Major
                    (Printf.sprintf
                       "Code node %s duplicates prove_by.cmds entry %S."
                       n.id cmd))
                (Util.duplicate_strings pb.pb_cmds) in
            bad_syntax @ dup_fs in
        legacy_fs @ cmd_fs)
      (Quest_spec.nodes q)

let check_intermediate_gate_pin (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  if not (is_forward_only_quest q) then []
  else
    match ctx.rc_execution_gates with
    | Some (full_gate, Some fast_gate) ->
        let full_trimmed = String.trim full_gate in
        let fast_trimmed = String.trim fast_gate in
        if full_trimmed = "" || fast_trimmed = "" then []
        else
          let pins_full cmd =
            let c = String.trim cmd in
            (full_trimmed <> fast_trimmed
             && Grade_evidence.Observations.covers_gate ~gate:full_trimmed c)
            || Grade_evidence.Observations.covers_gate ~gate:"./scripts/receipt" c
            || c = "scripts/receipt" in
          List.concat_map
            (fun (n : Quest_spec.node_spec) ->
              if n.kind <> Store.Code || Quest_spec.is_tail_code_node q n.id then []
              else
                List.filter_map
                  (fun cmd ->
                    if pins_full cmd then
                      Some
                        (mk ~evidence:(Printf.sprintf "%s:%s" n.id cmd) Nodes
                           "chapter.intermediate_pins_full_gate" Major
                           (Printf.sprintf
                              "Intermediate code node %s pins full gate %S in prove_by.cmds even though execution.fast_gate (%S) is configured; remove the full-gate command from prove_by.cmds so intermediate grading uses fast_gate."
                              n.id cmd fast_trimmed))
                    else None)
                  n.acceptance.prove_by.pb_cmds)
            (Quest_spec.nodes q)
    | _ -> []

let check_nodes (ctx : repo_ctx) =
  let q = ctx.rc_quest in
  let ns = Quest_spec.nodes q in
  let tldr_fs = check_node_tldr ctx in
  let name_fs = check_node_name ctx in
  let prove_by_fs = check_prove_by ctx in
  let gate_pin_fs = check_intermediate_gate_pin ctx in
  let split_wiring_fs = check_split_skill_wiring ctx in
  let signoff_fs = check_embedded_owner_signoff ctx in
  let mix_fs =
    List.filter_map
      (fun (n : Quest_spec.node_spec) ->
        let paths = tokenize_paths n.output in
        if has_skill_code_mix ~bp3_in_bp3:ctx.rc_bp3_in_bp3 paths then
          Some
            (mk ~evidence:n.id Nodes "chapter.skill_node_mixed" Major
               (Printf.sprintf
                  "Node %s mixes skill paths (skills/) and code paths (src/|scripts/) in output; isolate skill updates in their own node (step 6.6)."
                  n.id))
        else None)
      ns in
  let fanout_fs =
    List.filter_map
      (fun (n : Quest_spec.node_spec) ->
        let paths = tokenize_paths n.output in
        let (n_paths, n_subs) = fanout_metrics paths in
        if n_paths > 10 then
          Some
            (mk ~evidence:n.id Nodes "chapter.node_blast_wide" Minor
               (Printf.sprintf
                  "Node %s spans %d distinct output paths (> 10); split into smaller nodes during /quest to avoid context_bloat."
                  n.id n_paths))
        else if n.kind = Store.Code && is_high_fanout_output paths then
          Some
            (mk ~evidence:n.id Nodes "chapter.node_fanout_large" Minor
               (Printf.sprintf
                  "Code node %s spans %d output path patterns across %d top-level subsystems; consider splitting into smaller nodes to avoid context_bloat and grade cycle_outlier."
                  n.id n_paths n_subs))
        else None)
      ns in
  let alias_fs =
    check_avoided_aliases ~chapter:Nodes ctx
      (List.concat_map
         (fun (n : Quest_spec.node_spec) ->
           let ch_ts = match n.chapters with Some nc -> node_chapter_texts nc | None -> [] in
           [ n.title; n.intent ] @ Option.to_list n.tldr @ n.notes @ ch_ts)
         ns) in
  tldr_fs @ name_fs @ prove_by_fs @ gate_pin_fs @ mix_fs @ fanout_fs @ split_wiring_fs @ signoff_fs @ alias_fs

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
    if has_skill_code_mix ~bp3_in_bp3:ctx.rc_bp3_in_bp3 changed_files then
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

let render_json ?file ?digest ~quest ~chapter_opt ~lifecycle findings =
  let (c, m, mi) = counts findings in
  let file_json = match file with Some f -> [ ("file", `String f) ] | None -> [] in
  let digest_json = match digest with Some d -> [ ("digest", `String d) ] | None -> [] in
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
  ] @ file_json @ digest_json @ [
    ("chapter", (match chapter_opt with Some cid -> `String (chapter_id_to_string cid) | None -> `Null));
  ] @ lc_json @ [
    ("counts", `Assoc [ ("critical", `Int c); ("major", `Int m); ("minor", `Int mi) ]);
    ("findings", `List (List.map finding_to_json findings));
  ])

let render_table ?file ?digest ~quest ~chapter_opt ~lifecycle findings =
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
  (match file, digest with
   | Some f, Some d -> Printf.bprintf buf "  file: %s (digest=%s)\n" f d
   | Some f, None -> Printf.bprintf buf "  file: %s\n" f
   | None, _ -> ());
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
