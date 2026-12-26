(* pass — 100% pure cold planning-pass brief compiler for `bp3 pass list|render`.
   Zero I/O, zero mutable refs. Reuses Backpack.builtin_pass_ids,
   Brief.digest_of, and Brief.stub_instruction so planning passes and execution
   graders share one digest-verified 3-line prompt_stub mechanism without
   complecting their runtime contracts. *)

type skill_kind = Quest | Map | Red_ink

let valid_skills = [ "quest"; "map"; "red-ink" ]

let skill_kind_of_string = function
  | "quest" -> Some Quest
  | "map" -> Some Map
  | "red-ink" -> Some Red_ink
  | _ -> None

let skill_kind_to_string = function
  | Quest -> "quest"
  | Map -> "map"
  | Red_ink -> "red-ink"

type stage = Entry | Exit

let valid_stages = [ "entry"; "exit" ]

let stage_of_string = function
  | "entry" -> Some Entry
  | "exit" -> Some Exit
  | _ -> None

let stage_to_string = function
  | Entry -> "entry"
  | Exit -> "exit"

type target_ref =
  | Target_quest of string
  | Target_map of string

let target_ref_to_string = function
  | Target_quest q -> "quest:" ^ q
  | Target_map m -> "map:" ^ m

let target_key_of ~target ~intent =
  match target, intent with
  | Some (Target_quest q), _ -> "quest-" ^ q
  | Some (Target_map m), _ -> "map-" ^ m
  | None, Some it when String.trim it <> "" ->
      "intent-" ^ String.sub (Brief.digest_of (String.trim it)) 0 8
  | None, _ -> "ad-hoc"

type render_input = {
  skill : skill_kind;
  stage : stage;
  target : target_ref option;
  intent : string option;
  lifecycle : (Backpack.lifecycle * Quest_spec.lifecycle_source) option;
  lifecycle_note : string option;
  domains : Backpack.domain list;
  uses_tools : string list;
  context : Context_spec.t option;
  target_path : string option;
  target_raw : string option;
  force : bool;
  custom_prompts : (string * string) list;
}

type planned_pass = {
  pp_id : string;
  pp_model : Backpack.model_tier option;
  pp_prompt_file : string option;
  pp_skipped : bool;
  pp_skip_reason : string option;
  pp_header : string;
  pp_brief : string option;
  pp_digest : string option;
}

(* ---------- Pure target JSON inspection for red-ink Entry skip ---------- *)

let parse_json_opt raw =
  try Some (Yojson.Safe.from_string raw)
  with Yojson.Json_error _ -> None

let non_empty_str_field k j =
  match Json_decode.assoc_opt k j with
  | Some (`String s) -> String.trim s <> ""
  | _ -> false

let preflight_obj_populated = function
  | `Assoc _ as pf ->
      non_empty_str_field "summary" pf
      && (match Json_decode.assoc_opt "mode" pf with
          | Some (`String m) -> String.lowercase_ascii (String.trim m) <> "skipped"
          | _ -> true)
  | _ -> false

let has_preflight_of_raw raw =
  match parse_json_opt raw with
  | None -> false
  | Some j ->
      (match Json_decode.assoc_opt "chapters" j with
       | Some (`Assoc _ as ch) ->
           let in_shape =
             match Json_decode.assoc_opt "shape" ch with
             | Some (`Assoc _ as sh) ->
                 (match Json_decode.assoc_opt "preflight_research" sh with
                  | Some pf -> preflight_obj_populated pf
                  | None -> false)
             | _ -> false in
           let in_root_ch =
             match Json_decode.assoc_opt "preflight_research" ch with
             | Some pf -> preflight_obj_populated pf
             | None -> false in
           in_shape || in_root_ch
       | _ -> false)

let has_simplifier_of_raw raw =
  match parse_json_opt raw with
  | None -> false
  | Some j ->
      (match Json_decode.assoc_opt "chapters" j with
       | Some (`Assoc _ as ch) ->
           (match Json_decode.assoc_opt "red_chair" ch with
            | Some (`Assoc _ as rc) ->
                (match Json_decode.assoc_opt "findings" rc with
                 | Some (`List fs) ->
                     List.exists (fun f ->
                       match Json_decode.assoc_opt "rule_id" f with
                       | Some (`String rid) ->
                           String.starts_with ~prefix:"simplifier." (String.trim rid)
                       | _ -> false) fs
                 | _ -> false)
            | _ -> false)
       | _ -> false)

let should_skip (inp : render_input) pass_id =
  if inp.force || inp.skill <> Red_ink || inp.stage <> Entry then None
  else
    match inp.target_raw with
    | None -> None
    | Some raw ->
        if (pass_id = "codebase-spirit" || pass_id = "external-sota")
           && has_preflight_of_raw raw
        then Some "preflight_research already populated"
        else if pass_id = "simplifier" && has_simplifier_of_raw raw
        then Some "simplifier findings already recorded"
        else None

(* ---------- Pure brief & 3-line prompt_stub rendering ---------- *)

let header_for (spec : Backpack.pass_spec) (inp : render_input) =
  let tgt =
    match inp.target with
    | Some tr -> target_ref_to_string tr
    | None -> "ad-hoc" in
  Printf.sprintf "Pass %s/%s [%s] (%s)."
    (skill_kind_to_string inp.skill)
    (stage_to_string inp.stage)
    spec.ps_id tgt

let render_lifecycle_para (inp : render_input) =
  match inp.lifecycle with
  | None -> []
  | Some (lc, src) ->
      let note =
        match inp.lifecycle_note with
        | Some n when String.trim n <> "" -> " (note: " ^ String.trim n ^ ")"
        | _ -> "" in
      [ Printf.sprintf "Lifecycle: %s (source: %s) — %s%s"
          (Backpack.lifecycle_to_string lc)
          (Quest_spec.lifecycle_source_to_string src)
          (Backpack.lifecycle_posture lc) note ]

let render_domain_para ~domains ~uses_tools =
  let dom_lines =
    List.map
      (fun d ->
        Printf.sprintf "Domain: %s — %s"
          (Backpack.domain_to_string d)
          (Backpack.domain_posture d))
      (Backpack.canonicalize_domains domains) in
  let tools_line =
    match uses_tools with
    | [] -> []
    | ts ->
        [ Printf.sprintf "Uses tools: %s (run `bp3 tool teach <tool>` for live CLI contracts)"
            (String.concat ", " ts) ] in
  match dom_lines @ tools_line with
  | [] -> []
  | lines -> [ String.concat "\n" lines ]

let render_target_paras (inp : render_input) =
  let book_p =
    match inp.target_path with
    | Some p when String.trim p <> "" ->
        [ Printf.sprintf "Target Book: %s (read this file directly on disk; never rely on coordinator summaries)." p ]
    | _ -> [] in
  let intent_p =
    match inp.intent with
    | Some it when String.trim it <> "" ->
        [ "Intent: " ^ String.trim it ]
    | _ -> [] in
  book_p @ intent_p

let render_context_summary ~include_craft = function
  | None -> []
  | Some (ctx : Context_spec.t) ->
      let langs =
        ctx.rules.rc_languages
        |> List.map (fun (l : Context_spec.lang_spec) -> l.ls_name)
        |> String.concat ", " in
      let cli_doors = String.concat ", " ctx.rules.rc_surfaces_cli in
      let terms_line =
        ctx.terms.tc_terms
        |> List.map (fun (t : Concepts.term) ->
             match t.t_aliases with
             | [] -> t.t_name
             | al -> Printf.sprintf "%s (avoid: %s)" t.t_name (String.concat "/" al))
        |> String.concat "; " in
      let inv_lines =
        ctx.terms.tc_invariants
        |> List.map (fun (inv : Concepts.invariant) ->
             Printf.sprintf "- %s: %s" inv.inv_id inv.inv_rule) in
      let base =
        [ Printf.sprintf "Repo context (`context.json`, repo=%s): %s\n- Signed languages: %s\n- Signed CLI surfaces: %s\n- Canonical terms: %s"
            ctx.repo ctx.summary langs cli_doors terms_line ]
        @ (if inv_lines = [] then []
           else [ "Repo invariants:\n" ^ String.concat "\n" inv_lines ]) in
      let craft =
        if not include_craft then []
        else
          match ctx.craft with
          | Some crc -> [ Context_spec.render_craft_for_brief crc ]
          | None -> [] in
      base @ craft

let simplifier_rules_lines =
  [ "Rule IDs (emit ONLY these 4 concrete rule IDs, shaped directly for `chapters.red_chair.findings[]`):";
    "- `simplifier.cut` — drop an unnecessary feature, flag, stage, config key, or field entirely";
    "- `simplifier.collapse` — merge redundant types, modules, config blocks, or nodes into one orthogonal unit";
    "- `simplifier.simplify` — un-complect mixed concerns (e.g. static config vs runtime state, dual schemas, derived vs stored fields)";
    "- `simplifier.delete` — delete existing dead code, obsolete compat shims, or prose ceremony";
    "For each proposed node, name one responsibility and a concrete test that fails today. Can any behavior be proved independently? If so, propose a concrete split with a test per part. Otherwise name the invariant a split would break and ask for that reason in decisions.";
    "Aim for five minutes, 120 changed authored lines and four files (guidance, not gates). Count generated, fixture and mechanical churn separately. Learning value may suggest a split, never a risk rating or a reader gate.";
    "Deletion-test certification: if nothing can be cut or simplified, explicitly emit `0 cuts found — every piece load-bearing` with brief evidence." ]

let builtin_lens_body ~pass_id ~stage ~lifecycle =
  match pass_id, stage with
  | "codebase-spirit", _ ->
      String.concat "\n"
        [ "Role: Cold Codebase Spirit Auditor (Entry Pass).";
          "Mission: Inspect the real repository source files, `context.json` (`chapters.terms`, `chapters.rules`, `chapters.craft`), and existing tests before any design locks.";
          "Deliverables:";
          "- Existing modules, helpers, and pure pipelines to REUSE instead of reinventing (exact `file:line`).";
          "- Complete consumer & test-fixture blast list: every OCaml module, script, skill, and unit/shell test that touches affected types, schemas, or CLI flags (`file:line`).";
          "- Signed stack & invariant guardrails (`context.json#chapters.rules`, `chapters.terms.invariants`) that constrain the plan, plus any stale alpha constraints worth challenging (`craft.challenge-stale-constraints`).";
          "Output shape: concise structured bullet report grouped by Reuse / Affected Consumers & Tests / Invariants & Risks, citing exact `file:line`." ]
  | "external-sota", _ ->
      String.concat "\n"
        [ "Role: Cold External SOTA Researcher (Entry Pass).";
          "Mission: Research current external SOTA (official docs, peer-reviewed papers, production engineering practices) relevant to the intent/target Book, compare against `context.json#chapters.claims`, and surface pitfalls or better patterns before design locks.";
          "Deliverables:";
          "- 3-5 concrete `{source, takeaway}` references ready for `chapters.shape.preflight_research.sota_refs[]` (real URLs/citations only; never invent sources).";
          "- `constraints_challenged[]`: assumptions or legacy compromises that SOTA or current repo lifecycle suggests simplifying or rethinking.";
          "- Failure modes and anti-patterns observed in comparable tools/harnesses.";
          "Output shape: structured SOTA Refs (`source` + 1-line `takeaway`), Constraints Challenged, and Key Risks." ]
  | "simplifier", Entry ->
      String.concat "\n"
        ([ "Role: Cold Rich Hickey Simplifier (Entry Pass — Simple Made Easy & Density).";
           "Mission: Apply Rich Hickey's *Simple Made Easy* (`craft.simple-made-easy-density`) and YAGNI BEFORE design locks. Attack unnecessary complexity, premature abstractions, complected state/config/time dimensions, extra libraries, redundant flags, and schema bumps." ]
         @ simplifier_rules_lines
         @ [ "Output shape (per finding): `[severity: critical|major|minor] [rule_id: simplifier.{cut|collapse|simplify|delete}] <claim> — <file:line or chapter evidence> -> <concrete simpler shape>`." ])
  | "simplifier", Exit ->
      String.concat "\n"
        ([ "Role: Cold Rich Hickey Simplifier (Exit Pass — Deletion-First Cut List).";
           "Mission: Cold adversarial simplicity review of the drafted Quest/Map Book. Never trust author rationale. Subject EVERY proposed module, type, CLI flag, schema field, config knob, state transition, and node to Rich Hickey's *Simple Made Easy* (`craft.simple-made-easy-density`) deletion test." ]
         @ simplifier_rules_lines
         @ [ "Output shape (per finding): `[severity: critical|major|minor] [rule_id: simplifier.{cut|collapse|simplify|delete}] <claim> — <file:line or chapter path evidence> -> <exact cut/collapse/simplification>`." ])
  | "red-chair", _ ->
      let lifecycle_vectors =
        match lifecycle with
        | Some Backpack.Alpha ->
            [ "- `context.json#chapters.rules` violations (unlisted languages, libraries, or unsigned top-level CLI surfaces) and `lifecycle-single-source` edge cases (`blast_radius` is skipped in alpha).";
              "- Concurrency, destructive data/config safety, path safety, and desk cleanliness (`E_DIRTY_TREE`) failure modes; do NOT demand backwards-compat shims, migration helpers, or rollback tooling for hypothetical users.";
              "- External-setup hard-stop gate: in alpha, require a trailing `kind=\"human-actor\"` node ONLY for destructive data/config mutations or irreducible external credentials/accounts/secrets/money — never for optional migrations, non-destructive host config, or temp-desk owner smoke tests." ]
        | Some (Backpack.Beta | Backpack.Prod) | None ->
            [ "- `context.json#chapters.rules` violations (unlisted languages, libraries, or unsigned top-level CLI surfaces) and `lifecycle-single-source` / `blast_radius` edge cases.";
              "- Concurrency, crash/rollback, path safety, and desk cleanliness (`E_DIRTY_TREE`) failure modes.";
              "- External-setup hard-stop gate: if the quest introduces new external accounts, webhooks, Discord/Slack channels, secrets, or host-side config keys, require a trailing `kind=\"human-actor\"` node so unattended `/induct` pauses for owner provisioning before demo/release." ] in
      String.concat "\n"
        ([ "Role: Cold Red Chair Adversarial Reviewer (Exit Pass).";
           "Mission: Cold adversarial audit of the drafted Quest/Map Book directly against the repository codebase. Assume the author missed a consumer, a test fixture, a failure path, or a signed stack rule.";
           "Attack vectors:";
           "- Missing consumers or test fixtures that would break `make check-full` on an intermediate node.";
           "- Contract/CLI ambiguities, missing error codes (`E_*`), or illegal state transitions." ]
         @ lifecycle_vectors
         @ [ "Output shape (per finding, ready for `chapters.red_chair.findings[]`): `[severity: critical|major|minor] [rule_id: red-chair.<slug>] <claim> — <exact file:line or chapter evidence> -> <exact resolution>`." ])
  | other, _ ->
      Printf.sprintf "Role: Custom Planning Pass (%s)." other

let readonly_rules =
  String.concat "\n"
    [ "Rules:";
      "- Read-only planning pass: make NO edits to tracked files, NO commits, and NO `bp3 q` / `bp3 map` / `bp3 red-ink` state writes.";
      "- Ground every claim in exact `file:line`, chapter path, or verified external citation; never invent facts or file paths.";
      "- Return concise, high-signal findings as data in your final message." ]

let render_brief (spec : Backpack.pass_spec) (inp : render_input) =
  let header = header_for spec inp in
  let include_craft =
    spec.ps_id = "simplifier" || spec.ps_id = "codebase-spirit" || spec.ps_prompt_file <> None in
  let lens_section =
    match List.assoc_opt spec.ps_id inp.custom_prompts, spec.ps_prompt_file with
    | Some body, Some rel ->
        Printf.sprintf "Custom lens (%s, from `%s`):\n\n%s" spec.ps_id rel (String.trim body)
    | Some body, None ->
        Printf.sprintf "Custom lens (%s):\n\n%s" spec.ps_id (String.trim body)
    | None, _ ->
        builtin_lens_body ~pass_id:spec.ps_id ~stage:inp.stage
          ~lifecycle:(Option.map fst inp.lifecycle) in
  String.concat "\n\n"
    ([ header; readonly_rules ]
     @ render_lifecycle_para inp
     @ render_domain_para ~domains:inp.domains ~uses_tools:inp.uses_tools
     @ render_target_paras inp
     @ render_context_summary ~include_craft inp.context
     @ [ lens_section ])
  ^ "\n"

let prompt_stub_of_digest ~header ~brief_path ~digest =
  let meta = Printf.sprintf "Brief file: %s | Digest: %s" brief_path digest in
  (digest, header ^ "\n" ^ meta ^ "\n" ^ Brief.stub_instruction ^ "\n")

let prompt_stub_of ~header ~brief_path ~rendered =
  prompt_stub_of_digest ~header ~brief_path ~digest:(Brief.digest_of rendered)

let specs_for_stage (pp : Backpack.planning_passes) = function
  | Entry -> pp.pp_entry
  | Exit -> pp.pp_exit

let plan_stage (pp : Backpack.planning_passes) (inp : render_input) : planned_pass list =
  specs_for_stage pp inp.stage
  |> List.map (fun (spec : Backpack.pass_spec) ->
       let header = header_for spec inp in
       match should_skip inp spec.ps_id with
       | Some reason ->
           { pp_id = spec.ps_id; pp_model = spec.ps_model;
             pp_prompt_file = spec.ps_prompt_file;
             pp_skipped = true; pp_skip_reason = Some reason;
             pp_header = header; pp_brief = None; pp_digest = None }
       | None ->
           let body = render_brief spec inp in
           let digest = Brief.digest_of body in
           { pp_id = spec.ps_id; pp_model = spec.ps_model;
             pp_prompt_file = spec.ps_prompt_file;
             pp_skipped = false; pp_skip_reason = None;
             pp_header = header; pp_brief = Some body; pp_digest = Some digest })

(* ---------- Pure `bp3 pass list` formatters ---------- *)

let render_list_json (pp : Backpack.planning_passes) =
  `Assoc [
    ("ok", `Bool true);
    ("planning", Backpack.planning_passes_to_json pp);
  ]

let render_list_table (pp : Backpack.planning_passes) =
  let row stage_label (p : Backpack.pass_spec) =
    let model =
      match p.ps_model with
      | Some m -> Backpack.model_tier_to_string m
      | None -> "inherit" in
    let src =
      match p.ps_prompt_file with
      | Some f -> f
      | None -> "(builtin)" in
    [ stage_label; p.ps_id; model; src ] in
  let rows =
    List.map (row "entry") pp.pp_entry
    @ List.map (row "exit") pp.pp_exit in
  Db.format_table [ "STAGE"; "PASS"; "MODEL"; "SOURCE" ] rows

let render_list_ids (pp : Backpack.planning_passes) =
  let ids =
    List.map (fun (p : Backpack.pass_spec) -> "entry:" ^ p.ps_id) pp.pp_entry
    @ List.map (fun (p : Backpack.pass_spec) -> "exit:" ^ p.ps_id) pp.pp_exit in
  Db.format_list ids
