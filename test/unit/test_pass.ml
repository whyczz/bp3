(* Unit & QCheck2 tests for src/quest/pass.ml:
   4 built-in planning lenses (incl. Entry + Exit Hickey simplifier),
   multi-custom-pass custom_prompts lookup, red-ink Entry skip invariants,
   optional lifecycle (lifecycle-single-source), 3-line prompt_stub format,
   and pure determinism laws. *)
open OUnit2

let has s sub =
  try ignore (Str.search_forward (Str.regexp_string sub) s 0); true
  with Not_found -> false

let base_inp : Pass.render_input = {
  skill = Pass.Quest;
  stage = Pass.Entry;
  target = Some (Pass.Target_quest "2026-12-06-demo");
  intent = Some "Add SQLite cache";
  lifecycle = Some (Backpack.Alpha, Quest_spec.Repo_src);
  lifecycle_note = Some "Wright Brothers";
  domains = [];
  uses_tools = [];
  context = None;
  target_path = Some "docs/quests/2026-12-06-demo/quest.json";
  target_raw = None;
  force = false;
  custom_prompts = [];
}

let case_builtin_entry_and_exit_lenses _ =
  let entry_planned = Pass.plan_stage Backpack.default_planning_passes base_inp in
  assert_equal 3 (List.length entry_planned);
  assert_equal [ "codebase-spirit"; "external-sota"; "simplifier" ]
    (List.map (fun (p : Pass.planned_pass) -> p.pp_id) entry_planned);
  List.iter (fun (p : Pass.planned_pass) ->
    assert_bool "not skipped" (not p.pp_skipped);
    let body = Option.get p.pp_brief in
    assert_bool "has readonly rule" (has body "Read-only planning pass");
    assert_bool "has lifecycle" (has body "Lifecycle: alpha (source: repo)"))
    entry_planned;
  let simp_entry = List.nth entry_planned 2 in
  let se_body = Option.get simp_entry.pp_brief in
  assert_bool "simplifier entry has Hickey lens" (has se_body "Simple Made Easy");
  assert_bool "simplifier entry has simplifier.cut" (has se_body "simplifier.cut");
  assert_bool "simplifier entry has simplifier.collapse" (has se_body "simplifier.collapse");
  assert_bool "simplifier entry has simplifier.simplify" (has se_body "simplifier.simplify");
  assert_bool "simplifier entry has simplifier.delete" (has se_body "simplifier.delete");
  assert_bool "simplifier entry has 0 cuts certification" (has se_body "0 cuts found — every piece load-bearing");
  let exit_inp = { base_inp with stage = Pass.Exit; intent = None } in
  let exit_planned = Pass.plan_stage Backpack.default_planning_passes exit_inp in
  assert_equal [ "red-chair"; "simplifier" ]
    (List.map (fun (p : Pass.planned_pass) -> p.pp_id) exit_planned);
  let rc_body = Option.get (List.nth exit_planned 0).pp_brief in
  assert_bool "red-chair body has adversarial review" (has rc_body "Cold Red Chair");
  assert_bool "red-chair body checks external-setup trailing human-actor gate (#68)"
    (has rc_body "External-setup hard-stop gate" && has rc_body "kind=\"human-actor\"");
  let simp_exit = Option.get (List.nth exit_planned 1).pp_brief in
  List.iter (fun cue ->
    assert_bool cue (has se_body cue && has simp_exit cue);
    assert_bool "simplifier only" (not (has rc_body cue)))
    ["one responsibility"; "test that fails today"; "propose a concrete split";
     "invariant"; "guidance, not gates"; "120 changed authored lines"];
  assert_equal (Some (Brief.digest_of simp_exit)) (List.nth exit_planned 1).pp_digest;
  assert_bool "simplifier exit has deletion-first cut list" (has simp_exit "Deletion-First Cut List");
  assert_bool "simplifier exit has 0 cuts certification" (has simp_exit "0 cuts found — every piece load-bearing")

let case_optional_lifecycle_omitted_when_none _ =
  let inp = { base_inp with lifecycle = None; lifecycle_note = None } in
  let spec = List.hd Backpack.default_planning_passes.pp_entry in
  let body = Pass.render_brief spec inp in
  assert_bool "omits Lifecycle when None" (not (has body "Lifecycle:"));
  assert_bool "omits Domain when None" (not (has body "Domain:"));
  assert_bool "omits Uses tools when empty" (not (has body "Uses tools:"))

let case_domain_and_uses_tools_posture _ =
  let spec = List.hd Backpack.default_planning_passes.pp_entry in
  let inp =
    { base_inp with
      domains = [ Backpack.Llm_tool ];
      uses_tools = [ "dewey"; "margin" ] } in
  let body = Pass.render_brief spec inp in
  assert_bool "includes Domain: llm-tool posture"
    (has body "Domain: llm-tool — Dewey 4-class HTTP JSON stdout envelope");
  assert_bool "includes Uses tools line"
    (has body "Uses tools: dewey, margin");
  let dual_inp =
    { base_inp with
      domains = [ Backpack.Rich_web_ui; Backpack.Web_automation; Backpack.Llm_tool ];
      uses_tools = [] } in
  let dual_body = Pass.render_brief spec dual_inp in
  assert_bool "tri includes Domain: llm-tool posture"
    (has dual_body "Domain: llm-tool — Dewey 4-class HTTP JSON stdout envelope");
  assert_bool "tri includes Domain: web-automation posture"
    (has dual_body "Domain: web-automation — API-first");
  assert_bool "tri includes Domain: rich-web-ui posture"
    (has dual_body "Domain: rich-web-ui — Pure OCaml HTTP/JSON");
  let idx_lt = Str.search_forward (Str.regexp_string "Domain: llm-tool —") dual_body 0 in
  let idx_wa = Str.search_forward (Str.regexp_string "Domain: web-automation —") dual_body 0 in
  let idx_ui = Str.search_forward (Str.regexp_string "Domain: rich-web-ui —") dual_body 0 in
  assert_bool "canonical domain order (llm-tool < web-automation < rich-web-ui)"
    (idx_lt < idx_wa && idx_wa < idx_ui)

let case_multi_custom_prompts_lookup _ =
  let pp : Backpack.planning_passes = {
    pp_entry = [
      { ps_id = "quant-risk"; ps_model = Some Backpack.Pro; ps_prompt_file = Some "docs/passes/quant.md" };
      { ps_id = "sec-audit"; ps_model = None; ps_prompt_file = Some "docs/passes/sec.md" };
    ];
    pp_exit = Backpack.default_planning_passes.pp_exit;
  } in
  let inp = { base_inp with custom_prompts = [
    ("quant-risk", "Check VaR and tail slippage bounds.");
    ("sec-audit", "Check auth boundaries and secret leaks.");
  ] } in
  let planned = Pass.plan_stage pp inp in
  assert_equal 2 (List.length planned);
  let b0 = Option.get (List.nth planned 0).pp_brief in
  let b1 = Option.get (List.nth planned 1).pp_brief in
  assert_bool "first custom prompt rendered" (has b0 "Check VaR and tail slippage bounds.");
  assert_bool "first custom does not leak second" (not (has b0 "Check auth boundaries"));
  assert_bool "second custom prompt rendered" (has b1 "Check auth boundaries and secret leaks.");
  assert_equal None (List.nth planned 1).pp_model

let case_red_ink_skip_and_force_override _ =
  let populated_raw = {|{
    "version": 1,
    "quest": "demo",
    "chapters": {
      "shape": {
        "preflight_research": {
          "mode": "full",
          "summary": "Audited codebase and SOTA.",
          "files_read": ["src/quest/pass.ml"]
        }
      },
      "red_chair": {
        "findings": [
          { "id": "rc-1", "rule_id": "simplifier.cut", "severity": "major", "claim": "Cut flag" }
        ]
      }
    }
  }|} in
  let ri_inp = { base_inp with skill = Pass.Red_ink; stage = Pass.Entry; target_raw = Some populated_raw } in
  let planned = Pass.plan_stage Backpack.default_planning_passes ri_inp in
  assert_equal [ true; true; true ] (List.map (fun (p : Pass.planned_pass) -> p.pp_skipped) planned);
  assert_equal (Some "preflight_research already populated") (List.nth planned 0).pp_skip_reason;
  assert_equal (Some "preflight_research already populated") (List.nth planned 1).pp_skip_reason;
  assert_equal (Some "simplifier findings already recorded") (List.nth planned 2).pp_skip_reason;
  assert_equal None (List.nth planned 0).pp_brief;
  (* --force overrides all skips *)
  let forced = Pass.plan_stage Backpack.default_planning_passes { ri_inp with force = true } in
  assert_equal [ false; false; false ] (List.map (fun (p : Pass.planned_pass) -> p.pp_skipped) forced);
  (* Exit stage never skips even when findings exist *)
  let ri_exit = Pass.plan_stage Backpack.default_planning_passes { ri_inp with stage = Pass.Exit } in
  assert_equal [ false; false ] (List.map (fun (p : Pass.planned_pass) -> p.pp_skipped) ri_exit);
  (* Mode "skipped" in preflight_research does NOT trigger skip *)
  let skipped_pf = {|{"chapters":{"shape":{"preflight_research":{"mode":"skipped","summary":"trivial"}}}}|} in
  assert_bool "mode=skipped not treated as populated" (not (Pass.has_preflight_of_raw skipped_pf))

let case_prompt_stub_and_list_rendering _ =
  let spec = List.hd Backpack.default_planning_passes.pp_entry in
  let body = Pass.render_brief spec base_inp in
  let header = Pass.header_for spec base_inp in
  let bp = "/tmp/bp3-desks/bp3-12345678/briefs/passes/quest-demo/quest-entry-codebase-spirit.md" in
  let (digest, stub) = Pass.prompt_stub_of ~header ~brief_path:bp ~rendered:body in
  assert_equal (Brief.digest_of body) digest;
  assert_equal 32 (String.length digest);
  let lines = String.split_on_char '\n' (String.trim stub) in
  assert_equal 3 (List.length lines);
  assert_equal header (List.nth lines 0);
  assert_equal (Printf.sprintf "Brief file: %s | Digest: %s" bp digest) (List.nth lines 1);
  assert_equal Brief.stub_instruction (List.nth lines 2);
  let lj = Pass.render_list_json Backpack.default_planning_passes in
  assert_equal (`Bool true) (Yojson.Safe.Util.member "ok" lj);
  let entry_ids =
    Yojson.Safe.Util.(lj |> member "planning" |> member "entry" |> to_list
                      |> List.map (fun x -> x |> member "id" |> to_string)) in
  assert_equal [ "codebase-spirit"; "external-sota"; "simplifier" ] entry_ids;
  let tbl = Pass.render_list_table Backpack.default_planning_passes in
  assert_bool "table has STAGE header" (has tbl "STAGE");
  assert_bool "table has simplifier" (has tbl "simplifier")

(* ---------- QCheck2 laws ---------- *)

let gen_slug =
  let open QCheck2.Gen in
  let ch = oneof [ char_range 'a' 'z'; char_range '0' '9'; return '-' ] in
  map (fun s -> "p" ^ s) (string_size ~gen:ch (int_range 1 10))

let gen_text =
  let open QCheck2.Gen in
  let ch = oneof [ char_range 'a' 'z'; char_range '0' '9'; return ' '; return '-' ] in
  map (fun s -> "t" ^ s) (string_size ~gen:ch (int_range 1 24))

let law_brief_and_digest_deterministic =
  let open QCheck2.Gen in
  QCheck2.Test.make ~count:200 ~name:"law_brief_and_digest_deterministic"
    (quad gen_slug gen_text (oneof_list [ Pass.Quest; Pass.Map; Pass.Red_ink ])
       (oneof_list [ Pass.Entry; Pass.Exit ]))
    (fun (slug, intent, skill, stage) ->
       let inp = { base_inp with skill; stage; target = Some (Pass.Target_quest slug); intent = Some intent } in
       let a = Pass.plan_stage Backpack.default_planning_passes inp in
       let b = Pass.plan_stage Backpack.default_planning_passes inp in
       a = b
       && List.for_all (fun (p : Pass.planned_pass) ->
            match p.pp_brief, p.pp_digest with
            | Some body, Some dg -> dg = Brief.digest_of body && String.length dg = 32
            | None, None -> p.pp_skipped
            | _ -> false) a)

let law_red_ink_skip_invariants =
  let open QCheck2.Gen in
  QCheck2.Test.make ~count:200 ~name:"law_red_ink_skip_invariants"
    (quad bool bool bool (oneof_list [ Pass.Quest; Pass.Map; Pass.Red_ink ]))
    (fun (has_pf, has_simp, force, skill) ->
       let pf_json =
         if has_pf then {|"preflight_research":{"mode":"full","summary":"ok"}|}
         else {|"problem":"p"|} in
       let rc_json =
         if has_simp then {|[{"id":"1","rule_id":"simplifier.simplify","claim":"c"}]|}
         else {|[{"id":"1","rule_id":"red-chair.edge","claim":"c"}]|} in
       let raw = Printf.sprintf {|{"chapters":{"shape":{%s},"red_chair":{"findings":%s}}}|} pf_json rc_json in
       let inp = { base_inp with skill; stage = Pass.Entry; target_raw = Some raw; force } in
       let planned = Pass.plan_stage Backpack.default_planning_passes inp in
       let want_pf_skip = (skill = Pass.Red_ink) && (not force) && has_pf in
       let want_s_skip = (skill = Pass.Red_ink) && (not force) && has_simp in
       (List.nth planned 0).pp_skipped = want_pf_skip
       && (List.nth planned 1).pp_skipped = want_pf_skip
       && (List.nth planned 2).pp_skipped = want_s_skip)

let law_multi_custom_prompts_isolated =
  let open QCheck2.Gen in
  QCheck2.Test.make ~count:150 ~name:"law_multi_custom_prompts_isolated"
    (quad gen_slug gen_slug gen_text gen_text)
    (fun (s1, s2, b1, b2) ->
       let id1 = "a-" ^ s1 and id2 = "b-" ^ s2 in
       let body1 = "ALPHA:" ^ String.trim b1 and body2 = "BETA:" ^ String.trim b2 in
       let pp : Backpack.planning_passes = {
         pp_entry = [
           { ps_id = id1; ps_model = Some Backpack.Flash; ps_prompt_file = Some "p1.md" };
           { ps_id = id2; ps_model = Some Backpack.Pro; ps_prompt_file = Some "p2.md" };
         ];
         pp_exit = Backpack.default_planning_passes.pp_exit;
       } in
       let inp = { base_inp with custom_prompts = [ (id1, body1); (id2, body2) ] } in
       let planned = Pass.plan_stage pp inp in
       match planned with
       | [ p1; p2 ] ->
           (match p1.pp_brief, p2.pp_brief with
            | Some r1, Some r2 ->
                has r1 body1 && not (has r1 body2)
                && has r2 body2 && not (has r2 body1)
            | _ -> false)
       | _ -> false)

let case_red_chair_pass_lifecycle_gating_alpha_vs_beta_prod_none _ =
  let rc_spec = List.hd Backpack.default_planning_passes.pp_exit in
  let exit_base = { base_inp with stage = Pass.Exit; intent = None } in
  let alpha_body = Pass.render_brief rc_spec { exit_base with lifecycle = Some (Backpack.Alpha, Quest_spec.Repo_src) } in
  assert_bool "alpha red-chair pass keeps External-setup hard-stop gate"
    (has alpha_body "External-setup hard-stop gate");
  assert_bool "alpha red-chair pass keeps kind=\"human-actor\""
    (has alpha_body "kind=\"human-actor\"");
  assert_bool "alpha red-chair pass scopes human-actor to destructive/credentials"
    (has alpha_body "ONLY for destructive data/config mutations or irreducible external credentials/accounts/secrets/money");
  assert_bool "alpha red-chair pass rejects optional migrations / non-destructive host config / temp-desk smoke"
    (has alpha_body "never for optional migrations, non-destructive host config, or temp-desk owner smoke tests");
  assert_bool "alpha red-chair pass rejects compat-shim/rollback busywork"
    (has alpha_body "do NOT demand backwards-compat shims, migration helpers, or rollback tooling for hypothetical users");
  List.iter (fun (label, lc) ->
    let body = Pass.render_brief rc_spec { exit_base with lifecycle = lc } in
    assert_bool (label ^ " red-chair pass keeps External-setup hard-stop gate")
      (has body "External-setup hard-stop gate");
    assert_bool (label ^ " red-chair pass keeps host-side config keys wording")
      (has body "new external accounts, webhooks, Discord/Slack channels, secrets, or host-side config keys");
    assert_bool (label ^ " red-chair pass keeps crash/rollback vector")
      (has body "Concurrency, crash/rollback, path safety");
    assert_bool (label ^ " red-chair pass omits alpha relaxation")
      (not (has body "do NOT demand backwards-compat shims")))
    [ ("beta", Some (Backpack.Beta, Quest_spec.Repo_src));
      ("prod", Some (Backpack.Prod, Quest_spec.Repo_src));
      ("none", None) ]

let () =
  run_test_tt_main
    ("pass" >::: [
       "case_builtin_entry_and_exit_lenses" >:: case_builtin_entry_and_exit_lenses;
       "case_red_chair_pass_lifecycle_gating_alpha_vs_beta_prod_none" >:: case_red_chair_pass_lifecycle_gating_alpha_vs_beta_prod_none;
       "case_optional_lifecycle_omitted_when_none" >:: case_optional_lifecycle_omitted_when_none;
       "case_domain_and_uses_tools_posture" >:: case_domain_and_uses_tools_posture;
       "case_multi_custom_prompts_lookup" >:: case_multi_custom_prompts_lookup;
       "case_red_ink_skip_and_force_override" >:: case_red_ink_skip_and_force_override;
       "case_prompt_stub_and_list_rendering" >:: case_prompt_stub_and_list_rendering;
       QCheck_ounit.to_ounit2_test law_brief_and_digest_deterministic;
       QCheck_ounit.to_ounit2_test law_red_ink_skip_invariants;
       QCheck_ounit.to_ounit2_test law_multi_custom_prompts_isolated;
     ])
