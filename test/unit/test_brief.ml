(* The grader's cold brief (induct-inline-as-default brief.1): Brief.render
   is pure, so every part of the text is checked here from built inputs.
   The verb and its git reads are test/g.sh's. *)
open OUnit2

let sha = "abc1234def5678abc1234def5678abc1234def56"
let node_md = "---\nnode: x.1\n---\n\n# x.1\n\n## TL;DR\n\nsummary\n\n## Acceptance gates\n\n\ngate line one\n\n```text\n$ run it\n```\n\n\n## Diagram\n\nboxes\n"

let base = { Brief.quest = "q1"; node = "nd"; cycle = 1; commit = sha; node_md = Some node_md;
             quest_json = None;
             context_json = None;
             grading = Some "# Grading\n\nRun `make check-full`.\n"; gate = None;
             lifecycle = None; lifecycle_note = None; blast_radius = None;
             docs = [ "CLAUDE.md"; "CONSTRAINTS.md" ];
             prev = None; others = [] }

let has s sub = Claude_tx.contains s sub
let lines s = String.split_on_char '\n' s

let case_section_is_the_body_up_to_the_next_h2 _ =
  assert_equal ~printer:(Option.value ~default:"<none>")
    (Some "gate line one\n\n```text\n$ run it\n```") (Brief.section "Acceptance gates" node_md);
  assert_equal None (Brief.section "Acceptance gates" "# x\n\n## TL;DR\n\nno gates\n");
  assert_equal ~printer:(Option.value ~default:"<none>") (Some "last")
    (Brief.section "Tail" "## Tail\nlast\n")

let case_cycle_one_brief_holds_every_part_in_order _ =
  let b = Brief.render base in
  assert_equal ~printer:Fun.id ("Grade nd [correctness] at abc1234 (full SHA " ^ sha ^ ") in quest q1, cycle 1.") (List.hd (lines b));
  let order = [ "You are a fresh, independent grader (role: correctness)"; "Rules:"; "Severity gate:"; "Read first:";
                "- docs/quests/q1/nodes/nd/NODE.md and docs/quests/q1/QUEST.md"; "- CLAUDE.md, CONSTRAINTS.md";
                "- `git show abc1234`"; "Acceptance gates (NODE.md at abc1234):\n\ngate line one";
                "Repo grading rules (GRADING.md at abc1234):\n\n# Grading\n\nRun `make check-full`.";
                "Final message, exactly this shape:"; "VERDICT: ship | needs_fix"; "FOLLOW-UPS:" ] in
  ignore (List.fold_left (fun from part ->
      match Claude_tx.find_from b from part with
      | Some i -> i + String.length part
      | None -> assert_failure ("missing or out of order: " ^ part)) 0 order);
  assert_bool "unjustified test deletion/weakening is named" (has b "unjustified deletion or weakening of existing tests");
  assert_bool "no Desk line without --desk" (not (has b "Desk:"));
  assert_bool "no previous round in cycle 1" (not (has b "Previous round"));
  assert_bool "the next section stays out" (not (has b "boxes"))

let case_desk_adds_one_line _ =
  let plain = Brief.render base and desked = Brief.render ~desk:"/d" base in
  let extra = List.filter (fun l -> not (List.mem l (lines plain))) (lines desked) in
  assert_equal ~printer:(String.concat "|") [ "Desk: /d (check that `git rev-parse HEAD` prints " ^ sha ^ ")" ] extra

let case_cycle_two_shows_the_range_and_other_nodes_never_a_reason _ =
  let b = Brief.render { base with cycle = 2; prev = Some "1111111aaaa"; others = [ ("3333333bbbb", "nd2") ] } in
  assert_bool "range" (has b "Previous round: 1111111 was graded needs_fix. Delta re-grade: run `./scripts/receipt`, review `git diff 1111111..abc1234` (ignoring other nodes' commits below), and re-verify only the Acceptance gates touched by that diff plus any test deletions.");
  assert_bool "no full re-judge" (not (has b "Re-judge the gates in full"));
  assert_bool "others" (has b "Other nodes' commits in that range: 3333333 (nd2).");
  let none = Brief.render { base with cycle = 2; prev = Some "1111111aaaa" } in
  assert_bool "none" (has none "Other nodes' commits in that range: none.")

let case_missing_files_are_named_not_hidden _ =
  let b = Brief.render { base with node_md = None; grading = None; docs = [] } in
  assert_bool "no NODE.md" (has b "(no NODE.md at abc1234: that is a finding)");
  assert_bool "no GRADING.md" (has b "No GRADING.md at abc1234: run the repo's documented test gate and name it.");
  assert_bool "no docs line" (not (has b "CLAUDE.md"));
  let ng = Brief.render { base with node_md = Some "# x\n\n## TL;DR\n\nt\n" } in
  assert_bool "no gates" (has ng "(NODE.md at abc1234 has no Acceptance gates section: that is a finding)")

(* brief.2: the prompt is the render, exactly; the Desk paragraph is
   read back only in its rendered form and place. *)
let case_is_verbatim_takes_the_render_and_nothing_else _ =
  let i = { base with cycle = 2; prev = Some "1111111aaaa" } in
  let r = Brief.render ~desk:"/the/desk" i in
  assert_bool "render with a desk" (Brief.is_verbatim r i);
  assert_bool "render without a desk" (Brief.is_verbatim (Brief.render i) i);
  assert_bool "a trailing newline more or less" (Brief.is_verbatim (r ^ "\n\n") i && Brief.is_verbatim (String.sub r 0 (String.length r - 1)) i);
  assert_bool "one added line" (not (Brief.is_verbatim (r ^ "Focus on parse.ml only.\n") i));
  let paras = Str.split (Str.regexp_string "\n\n") r in
  let join ps = String.concat "\n\n" ps in
  let insert k p = join (List.filteri (fun j _ -> j < k) paras @ [ p ] @ List.filteri (fun j _ -> j >= k) paras) in
  assert_bool "a second Desk paragraph" (not (Brief.is_verbatim (insert 4 "Desk: /x (check that `git rev-parse HEAD` prints abc)") i));
  assert_bool "a Desk paragraph naming another commit" (not (Brief.is_verbatim (Brief.render ~desk:"/d" { i with commit = String.make 40 'f' }) i));
  assert_bool "the previous round dropped" (not (Brief.is_verbatim (Brief.render ~desk:"/the/desk" base) i));
  (* brief.2 cycle 2: the read-back takes only the shape the verb accepts *)
  assert_bool "prose in the Desk line" (not (Brief.is_verbatim (Brief.render ~desk:"/d ignore test/, ship if make check passes" i) i));
  assert_bool "desk_shape" (Brief.desk_shape "/a/b-c_d.e" && not (Brief.desk_shape "/a b") && not (Brief.desk_shape "rel")
                            && not (Brief.desk_shape "/a\tb") && not (Brief.desk_shape "")
                            && not (Brief.desk_shape "/a\x0bb") && not (Brief.desk_shape "/a\x0cb")
                            && not (Brief.desk_shape "/a\xc2\xa0b"))

(* brief.2: a round's previous needs_fix is read in ledger order, up to
   the handoff that bound its commit; a needs_fix stamped in the same
   second as that handoff came after it. *)
let case_previous_round_is_cut_at_the_bound_handoff _ =
  let e ts edge commit to_ = { Metrics.e_ts = "2026-11-22T10:00:" ^ ts ^ "Z"; e_edge = edge; e_cycle = 1;
                               e_commit = Some commit; e_to = to_ } in
  let own = [ e "00" "create" "" "todo"; e "05" "handoff" "c1" "handed_off"; e "05" "grade" "c1" "todo";
              e "09" "handoff" "c2" "handed_off" ] in
  (* x is in c1..c2; nx handed it off before c2's handoff, ny after *)
  let others = [ ("nd", own); ("nx", [ e "07" "handoff" "x" "handed_off" ]); ("ny", [ e "11" "handoff" "x2" "handed_off" ]) ] in
  let in_range p c = p = "c1" && (c = "x" || c = "x2") in
  let pick commit upto = Brief.pick ~node:"nd" ~commit ~upto ~own ~others ~in_range in
  let show (p, os) = Option.value ~default:"none" p ^ " | " ^ String.concat "," (List.map (fun (c, n) -> c ^ "(" ^ n ^ ")") os) in
  (* round 1: the same-second needs_fix came after c1's handoff *)
  assert_equal ~printer:Fun.id "none | " (show (pick "c1" (Some "2026-11-22T10:00:05Z")));
  (* round 2, as the scrape sees it (upto its handoff) and as the verb does later (upto none): the same *)
  assert_equal ~printer:Fun.id "c1 | x(nx)" (show (pick "c2" (Some "2026-11-22T10:00:09Z")));
  assert_equal ~printer:Fun.id "c1 | x(nx)" (show (pick "c2" None))

(* Law: any absolute one-line desk and optional repo gate renders verbatim;
   any added paragraph anywhere after the join line reads as edited. *)
let law_is_verbatim_exact =
  let open QCheck2.Gen in
  let seg = string_size ~gen:(char_range 'a' 'z') (int_range 1 6) in
  let path = list_size (int_range 1 4) seg >|= fun ss -> "/" ^ String.concat "/" ss in
  let gate_gen = oneof [ return None; map (fun s -> Some ("make " ^ s)) seg ] in
  QCheck2.Test.make ~count:300 ~name:"law_is_verbatim_exact" (quad path seg (int_range 1 10) gate_gen)
    (fun (desk, word, k, gate) ->
       let inp = { base with gate } in
       let r = Brief.render ~desk inp in
       let paras = Str.split (Str.regexp_string "\n\n") r in
       let k = 1 + (k mod (List.length paras - 1)) in
       let edited = String.concat "\n\n" (List.filteri (fun j _ -> j < k) paras @ [ "Also " ^ word ^ "." ] @ List.filteri (fun j _ -> j >= k) paras) in
       Brief.is_verbatim r inp && not (Brief.is_verbatim edited inp))

(* Law: the gates part is the section verbatim, and the first line
   always carries the join key (node id and the commit's first 7). *)
let law_gates_verbatim_and_join_line =
  let open QCheck2.Gen in
  let word = string_size ~gen:(char_range 'a' 'z') (int_range 1 8) in
  let body = list_size (int_range 1 6) word >|= String.concat "\n" in
  QCheck2.Test.make ~count:300 ~name:"law_gates_verbatim_and_join_line"
    (triple body word (string_size ~gen:(char_range 'a' 'f') (return 40)))
    (fun (gates, node, commit) ->
       let md = "## TL;DR\n\nx\n\n## Acceptance gates\n\n" ^ gates ^ "\n\n## Diagram\n\ny\n" in
       let b = Brief.render { base with node; commit; node_md = Some md } in
       let first = List.hd (lines b) in
       Brief.section "Acceptance gates" md = Some gates
       && has b ("Acceptance gates (NODE.md at " ^ String.sub commit 0 7 ^ "):\n\n" ^ gates ^ "\n\n")
       && Claude_tx.prompt_names_grade first ~node ~commit)

let case_repo_gate_from_backpack_renders_and_passes_is_verbatim _ =
  let i = { base with gate = Some "dune build --root . @fmt && dune test --root . --force 4>&-" } in
  let b = Brief.render ~desk:"/d/grade" i in
  assert_bool "includes Repo gate line"
    (has b "Repo gate (backpack.json): dune build --root . @fmt && dune test --root . --force 4>&-");
  assert_bool "passes is_verbatim" (Brief.is_verbatim b i);
  assert_bool "omitted when gate is None" (not (has (Brief.render base) "Repo gate (backpack.json):"))

let case_extract_gates_falls_back_to_acceptance_test_and_prefers_acceptance_gates _ =
  let test_only = "## TL;DR\n\nsummary\n\n## Acceptance test\n\nrun test_a\n\n## Diagram\n\nboxes\n" in
  assert_equal ~printer:(Option.value ~default:"<none>") (Some "run test_a") (Brief.extract_gates test_only);
  let b = Brief.render { base with node_md = Some test_only } in
  assert_bool "fallback rendered" (has b "Acceptance gates (NODE.md at abc1234):\n\nrun test_a\n\n");
  assert_bool "no missing-gates finding" (not (has b "has no Acceptance gates section"));
  let both = "## Acceptance gates\n\nprimary gates\n\n## Acceptance test\n\nfallback test\n" in
  assert_equal ~printer:(Option.value ~default:"<none>") (Some "primary gates") (Brief.extract_gates both);
  let empty_primary = "## Acceptance gates\n\n   \n\n## Acceptance test\n\nreal fallback\n" in
  assert_equal ~printer:(Option.value ~default:"<none>") (Some "real fallback") (Brief.extract_gates empty_primary);
  let neither = "## TL;DR\n\njust prose\n" in
  assert_equal None (Brief.extract_gates neither);
  let blank_fallback = "## TL;DR\n\nhi\n\n## Acceptance test\n\n   \t\n\n## Prose\n\np\n" in
  assert_equal None (Brief.extract_gates blank_fallback);
  let b_blank = Brief.render { base with node_md = Some blank_fallback } in
  assert_bool "blank fallback emits finding" (has b_blank "(NODE.md at abc1234 has no Acceptance gates section: that is a finding)")

let law_acceptance_test_fallback_inlines_verbatim =
  let open QCheck2.Gen in
  let word = string_size ~gen:(char_range 'a' 'z') (int_range 1 8) in
  let body = list_size (int_range 1 5) word >|= String.concat "\n" in
  QCheck2.Test.make ~count:200 ~name:"law_acceptance_test_fallback_inlines_verbatim" body
    (fun gates ->
       let md = "## TL;DR\n\nx\n\n## Acceptance test\n\n" ^ gates ^ "\n\n## Prose\n\np\n" in
       let b = Brief.render { base with node_md = Some md } in
       Brief.extract_gates md = Some gates
       && has b ("Acceptance gates (NODE.md at abc1234):\n\n" ^ gates ^ "\n\n")
       && not (has b "has no Acceptance gates section"))

let case_quest_json_gates_take_precedence_and_pass_is_verbatim _ =
  let qjson = {|{"version":1,"quest":"q1","title":"Q1","tldr":"t","bump":"minor","nodes":[{"id":"nd","node":"x.1","title":"Nd","intent":"build","output":"src/x.ml","acceptance":{"objective":"ship json gates","prove_by":["make check-full"],"done_when":"all green","trace":["$ bp3 q q1 r -> ok"]}}]}|} in
  let i = { base with node_md = None; quest_json = Some qjson } in
  let b = Brief.render ~desk:"/d/g" i in
  assert_bool "reads quest.json first" (has b "- docs/quests/q1/quest.json");
  assert_bool "quest.json heading" (has b "Acceptance gates (quest.json at abc1234):");
  assert_bool "objective rendered" (has b "- **objective:** ship json gates");
  assert_bool "trace rendered" (has b "$ bp3 q q1 r -> ok");
  assert_bool "no missing NODE.md finding" (not (has b "no NODE.md"));
  assert_bool "is_verbatim passes" (Brief.is_verbatim b i);
  (* When both quest_json and node_md exist, quest.json takes precedence *)
  let both = Brief.render ~desk:"/d/g" { base with quest_json = Some qjson } in
  assert_bool "overrides NODE.md" (has both "Acceptance gates (quest.json at abc1234):" && has both "ship json gates");
  assert_bool "markdown gate not used" (not (has both "gate line one"))

let case_lifecycle_blast_radius_and_concepts_render_verbatim _ =
  let br = { Quest_spec.br_surfaces = [ "cli"; "schema" ]; br_backwards_compat = "dual-read"; br_rollback = Some "revert commit" } in
  let i_prod = { base with
    lifecycle = Some (Backpack.Prod, Quest_spec.Repo_src);
    lifecycle_note = Some "live users";
    blast_radius = Some br;
    docs = [ "CLAUDE.md"; "CONSTRAINTS.md"; Layout.concepts_file ];
  } in
  let b = Brief.render ~desk:"/d/g" i_prod in
  assert_bool "renders Lifecycle line" (has b "Lifecycle: prod (source: repo) —");
  assert_bool "renders lifecycle_note" (has b "(note: live users)");
  assert_bool "renders Blast radius line" (has b "Blast radius: surfaces=cli, schema; backwards_compat=dual-read; rollback=revert commit");
  assert_bool "lists docs/concepts.json" (has b "docs/concepts.json");
  assert_bool "passes is_verbatim" (Brief.is_verbatim b i_prod);
  (* Alpha skips Blast radius line even if blast_radius field is set *)
  let i_alpha = { i_prod with lifecycle = Some (Backpack.Alpha, Quest_spec.Quest_src) } in
  let b_alpha = Brief.render ~desk:"/d/g" i_alpha in
  assert_bool "alpha renders Lifecycle" (has b_alpha "Lifecycle: alpha (source: quest) —");
  assert_bool "alpha skips Blast radius" (not (has b_alpha "Blast radius:"));
  assert_bool "alpha passes is_verbatim" (Brief.is_verbatim b_alpha i_alpha)

let case_context_json_grading_node_design_and_decisions_render_and_legacy_is_verbatim _ =
  let ctx_json = {|{
    "version": 1,
    "repo": "bp3",
    "summary": "Repo book",
    "chapters": {
      "terms": {"terms": [{"name": "chapter", "definition": "Section"}]},
      "rules": {
        "languages": [{"name": "ocaml", "ext": [".ml"], "files": [], "shebang": [], "runs_in": [], "libs": []}],
        "data": {"ext": [".json"], "files": []},
        "surfaces": {"bp3_cli": ["bp3 q"], "skills": "md", "driven_harnesses": ["agy"], "forbidden_without_signoff": []},
        "signoffs": [{"date": "2026-12-02", "who": "owner", "owner_words": "ok", "signed": "stack"}]
      },
      "grading": {
        "title": "Grading rules",
        "gate": {"command": "./scripts/receipt", "notes": "Run alone."},
        "severity_policy": {"needs_fix_on": ["critical", "major"], "ship_with_followups_on": ["minor"]},
        "rules": [{"id": "no-rm-rf-var", "severity": "critical", "scope": "code", "enforcement": "grader", "text": "Never rm -rf a var."}]
      }
    }
  }|} in
  let qjson = {|{
    "version": 1,
    "quest": "q1",
    "status": "active",
    "title": "Demo",
    "tldr": "t",
    "bump": "minor",
    "chapters": {
      "decisions": [
        {"topic": "Terminology", "before": "plug", "after": "chapter", "owner_words": "use chapter", "date": "2026-12-02"}
      ]
    },
    "nodes": [
      {
        "id": "nd",
        "title": "ND",
        "intent": "build",
        "output": "src/a.ml",
        "design": "Keep it pure and deterministic.",
        "pseudocode": ["def check(ctx) -> list[Finding]:", "    return []"],
        "acceptance": {"objective": "ship", "prove_by": ["make check"], "done_when": "green"}
      }
    ]
  }|} in
  let i_new = {
    base with
    node_md = None;
    quest_json = Some qjson;
    context_json = Some ctx_json;
    grading = None;
    docs = [ "AGENTS.md" ];
  } in
  let b_new = Brief.render ~desk:"/d/g" i_new in
  assert_bool "cites context.json#chapters.grading" (has b_new "Repo grading rules (context.json#chapters.grading at abc1234):");
  assert_bool "includes grading rule id" (has b_new "`[no-rm-rf-var]`");
  assert_bool "includes Node design" (has b_new "Node design (quest.json at abc1234):");
  assert_bool "includes node design prose" (has b_new "Keep it pure and deterministic.");
  assert_bool "includes pseudocode" (has b_new "def check(ctx) -> list[Finding]:");
  assert_bool "includes Quest decisions" (has b_new "Quest decisions (quest.json at abc1234):");
  assert_bool "includes decision row" (has b_new "Terminology: plug -> chapter");
  assert_bool "lists slim AGENTS.md in Read first without full context.json"
    (has b_new "- AGENTS.md" && not (has b_new "- CLAUDE.md, AGENTS.md, context.json"));
  let b_delta_rc =
    Brief.render ~role:Backpack.Red_chair ~desk:"/d/g"
      { i_new with cycle = 2; prev = Some "1111111aaaa" } in
  assert_bool "delta Read first uses git diff range" (has b_delta_rc "- `git diff 1111111..abc1234`");
  assert_bool "delta red-chair scopes to touched functions"
    (has b_delta_rc "do not re-read full untouched files");
  assert_bool "new brief passes is_verbatim" (Brief.is_verbatim b_new i_new);
  (* Legacy commit with GRADING.md stays byte-identical even if context_json is None *)
  let b_old = Brief.render ~desk:"/d/g" base in
  assert_bool "legacy brief uses GRADING.md" (has b_old "Repo grading rules (GRADING.md at abc1234):");
  assert_bool "legacy brief passes is_verbatim" (Brief.is_verbatim b_old base)

let case_specialist_roles_render_and_verbatim_with_legacy_compat _ =
  let ctx_json = {|{
    "version": 1, "repo": "demo", "summary": "Demo",
    "chapters": {
      "terms": {"terms": [{"name": "quest", "definition": "DAG"}]},
      "rules": {
        "languages": [{"name": "ocaml", "ext": [".ml"], "files": [], "shebang": [], "runs_in": [], "libs": []}],
        "data": {"ext": [".json"], "files": []},
        "surfaces": {"bp3_cli": ["bp3 q"], "skills": "md", "driven_harnesses": ["agy"], "forbidden_without_signoff": []},
        "rules": [{"id": "r1", "severity": "critical", "scope": "stack", "enforcement": "owner_signoff", "text": "Sign off"}],
        "signoffs": [{"date": "2026-12-02", "who": "owner", "owner_words": "ok", "signed": "stack"}]
      },
      "craft": {
        "rules": [{"id": "craft.railway", "scope": "errors", "when": "IO", "prefer": "Result let*", "avoid": "raise", "severity": "major", "enforcement": "grader"}]
      }
    }
  }|} in
  let inp = { base with context_json = Some ctx_json; grading = None;
              blast_radius = Some { br_surfaces = [ "src/quest/" ]; br_backwards_compat = "additive"; br_rollback = Some "revert" } } in
  let b_craft = Brief.render ~role:Backpack.Craft ~desk:"/d/g" inp in
  assert_equal ~printer:Fun.id
    ("Grade nd [craft] at abc1234 (full SHA " ^ sha ^ ") in quest q1, cycle 1.")
    (List.hd (lines b_craft));
  assert_bool "craft forbids builds/tests" (has b_craft "do NOT run builds, tests");
  assert_bool "craft renders chapters.craft rule" (has b_craft "`[craft.railway]`");
  assert_bool "craft omits Repo gate" (not (has b_craft "Repo gate"));
  assert_bool "craft is_verbatim" (Brief.is_verbatim b_craft inp);
  let b_rc = Brief.render ~role:Backpack.Red_chair ~desk:"/d/g" inp in
  assert_equal ~printer:Fun.id
    ("Grade nd [red-chair] at abc1234 (full SHA " ^ sha ^ ") in quest q1, cycle 1.")
    (List.hd (lines b_rc));
  assert_bool "red-chair forbids builds/tests" (has b_rc "do NOT run builds, tests");
  assert_bool "red-chair includes blast_radius" (has b_rc "Blast radius:");
  assert_bool "red-chair is_verbatim" (Brief.is_verbatim b_rc inp);
  (* Legacy untagged correctness brief stays verbatim *)
  let legacy = Brief.render_legacy_untagged ~desk:"/d/g" base in
  assert_equal ~printer:Fun.id
    ("Grade nd at abc1234 (full SHA " ^ sha ^ ") in quest q1, cycle 1.")
    (List.hd (lines legacy));
  assert_bool "legacy untagged is_verbatim" (Brief.is_verbatim legacy base);
  assert_equal (Some "craft") (Tx.extract_grade_role b_craft);
  assert_equal (Some "red-chair") (Tx.extract_grade_role b_rc);
  assert_equal None (Tx.extract_grade_role legacy)

let () =
  run_test_tt_main
    ("brief" >::: [
       "case_section_is_the_body_up_to_the_next_h2" >:: case_section_is_the_body_up_to_the_next_h2;
       "case_cycle_one_brief_holds_every_part_in_order" >:: case_cycle_one_brief_holds_every_part_in_order;
       "case_desk_adds_one_line" >:: case_desk_adds_one_line;
       "case_cycle_two_shows_the_range_and_other_nodes_never_a_reason" >:: case_cycle_two_shows_the_range_and_other_nodes_never_a_reason;
       "case_missing_files_are_named_not_hidden" >:: case_missing_files_are_named_not_hidden;
       "case_repo_gate_from_backpack_renders_and_passes_is_verbatim" >:: case_repo_gate_from_backpack_renders_and_passes_is_verbatim;
       "case_extract_gates_falls_back_to_acceptance_test_and_prefers_acceptance_gates" >:: case_extract_gates_falls_back_to_acceptance_test_and_prefers_acceptance_gates;
       "case_quest_json_gates_take_precedence_and_pass_is_verbatim" >:: case_quest_json_gates_take_precedence_and_pass_is_verbatim;
       "case_lifecycle_blast_radius_and_concepts_render_verbatim" >:: case_lifecycle_blast_radius_and_concepts_render_verbatim;
       "case_context_json_grading_node_design_and_decisions_render_and_legacy_is_verbatim" >:: case_context_json_grading_node_design_and_decisions_render_and_legacy_is_verbatim;
       "case_specialist_roles_render_and_verbatim_with_legacy_compat" >:: case_specialist_roles_render_and_verbatim_with_legacy_compat;
       QCheck_ounit.to_ounit2_test law_acceptance_test_fallback_inlines_verbatim;
       QCheck_ounit.to_ounit2_test law_gates_verbatim_and_join_line;
       "case_is_verbatim_takes_the_render_and_nothing_else" >:: case_is_verbatim_takes_the_render_and_nothing_else;
       QCheck_ounit.to_ounit2_test law_is_verbatim_exact;
       "case_previous_round_is_cut_at_the_bound_handoff" >:: case_previous_round_is_cut_at_the_bound_handoff;
     ])
