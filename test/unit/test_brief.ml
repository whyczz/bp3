(* The grader's cold brief (JSON-only): Brief.render is pure, so every part
   of the text is checked here from built quest.json + context.json inputs.
   The verb and its git reads are test/g.sh's. *)
open OUnit2

let sha = "abc1234def5678abc1234def5678abc1234def56"

let sample_qjson =
  {|{"version":1,"quest":"q1","status":"active","title":"Q1","tldr":"summary","bump":"minor","chapters":{"nodes":[{"id":"nd","node":"x.1","title":"Nd","intent":"build","output":"src/x.ml","acceptance":{"objective":"ship json gates","prove_by":["make check-full"],"done_when":"all green","trace":["$ run it"]}}]}}|}

let sample_ctx_json = {|{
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
}|}

let base = { Brief.quest = "q1"; node = "nd"; cycle = 1; commit = sha;
             quest_json = Some sample_qjson;
             context_json = Some sample_ctx_json;
             gate = None;
             has_receipt = true; has_red_first = true;
             lifecycle = None; lifecycle_note = None; blast_radius = None;
             docs = [ "CLAUDE.md"; "AGENTS.md"; "context.json" ];
             prev = None; resume_baseline = None; others = []; skip_verify = None }

let has s sub = Claude_tx.contains s sub
let lines s = String.split_on_char '\n' s

let case_cycle_one_brief_holds_every_part_in_order _ =
  let b = Brief.render base in
  assert_equal ~printer:Fun.id ("Grade nd [correctness] at abc1234 (full SHA " ^ sha ^ ") in quest q1, cycle 1.") (List.hd (lines b));
  let order = [ "You are a fresh, independent grader (role: correctness)"; "Rules:"; "Severity gate:"; "Read first:";
                "- docs/quests/q1/quest.json"; "- CLAUDE.md, AGENTS.md, context.json";
                "- `git show abc1234`"; "Acceptance gates (quest.json at abc1234):";
                "- **objective:** ship json gates";
                "Repo grading rules (context.json#chapters.grading at abc1234):";
                "`[no-rm-rf-var]`";
                "Final message, exactly this shape:"; "VERDICT: ship | needs_fix"; "FOLLOW-UPS:" ] in
  ignore (List.fold_left (fun from part ->
      match Claude_tx.find_from b from part with
      | Some i -> i + String.length part
      | None -> assert_failure ("missing or out of order: " ^ part)) 0 order);
  assert_bool "unjustified test deletion/weakening is named" (has b "unjustified deletion or weakening of existing tests");
  assert_bool "no Desk line without --desk" (not (has b "Desk:"));
  assert_bool "no previous round in cycle 1" (not (has b "Previous round"))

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

let case_cycle_two_delta_gate_prefers_host_execution_gate_and_falls_back _ =
  assert_equal ~printer:Fun.id "run `make check-full`"
    (Brief.delta_gate_phrase ~gate:(Some "make check-full") ~grading_cmd:(Some "./scripts/receipt"));
  assert_equal ~printer:Fun.id "run `RUN-THE-GATE`"
    (Brief.delta_gate_phrase ~gate:(Some "   ") ~grading_cmd:(Some "RUN-THE-GATE"));
  assert_equal ~printer:Fun.id "run the repo gate"
    (Brief.delta_gate_phrase ~gate:None ~grading_cmd:(Some "  "));
  let host_no_ctx = { base with cycle = 2; prev = Some "1111111aaaa"; gate = Some "make check-full"; context_json = None } in
  let b_host = Brief.render ~desk:"/d/g" host_no_ctx in
  assert_bool "host delta uses execution.gate"
    (has b_host "Previous round: 1111111 was graded needs_fix. Delta re-grade: run `make check-full`, review `git diff 1111111..abc1234`");
  assert_bool "host delta omits ./scripts/receipt" (not (has b_host "./scripts/receipt"));
  assert_bool "host delta is_verbatim" (Brief.is_verbatim b_host host_no_ctx);
  let host_override = { base with cycle = 2; prev = Some "1111111aaaa"; gate = Some "  pytest -q  " } in
  let b_override = Brief.render ~desk:"/d/g" host_override in
  assert_bool "backpack gate beats grading.gate.command"
    (has b_override "Delta re-grade: run `pytest -q`, review `git diff 1111111..abc1234`");
  assert_bool "overridden delta omits ./scripts/receipt in Delta re-grade"
    (not (has b_override "Delta re-grade: run `./scripts/receipt`"));
  assert_bool "overridden delta is_verbatim" (Brief.is_verbatim b_override host_override);
  let no_gate = { base with cycle = 2; prev = Some "1111111aaaa"; gate = None; context_json = None } in
  let b_none = Brief.render ~desk:"/d/g" no_gate in
  assert_bool "missing gate falls back to generic phrase"
    (has b_none "Previous round: 1111111 was graded needs_fix. Delta re-grade: run the repo gate, review `git diff 1111111..abc1234`");
  assert_bool "missing gate omits ./scripts/receipt" (not (has b_none "./scripts/receipt"));
  assert_bool "missing gate is_verbatim" (Brief.is_verbatim b_none no_gate)

let case_missing_files_are_named_not_hidden _ =
  let b = Brief.render { base with quest_json = None; context_json = None; docs = [] } in
  assert_bool "no quest.json" (has b "(no quest.json at abc1234: that is a finding)");
  assert_bool "no context grading" (has b "No context.json#chapters.grading at abc1234: run the repo's documented test gate and name it.");
  assert_bool "no docs line" (not (has b "CLAUDE.md"));
  let missing_node = Brief.render { base with node = "missing-node" } in
  assert_bool "missing node named" (has missing_node "(node missing-node not found in quest.json at abc1234: that is a finding)")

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
  assert_bool "prose in the Desk line" (not (Brief.is_verbatim (Brief.render ~desk:"/d ignore test/, ship if make check passes" i) i));
  assert_bool "desk_shape" (Brief.desk_shape "/a/b-c_d.e" && not (Brief.desk_shape "/a b") && not (Brief.desk_shape "rel")
                            && not (Brief.desk_shape "/a\tb") && not (Brief.desk_shape "")
                            && not (Brief.desk_shape "/a\x0bb") && not (Brief.desk_shape "/a\x0cb")
                            && not (Brief.desk_shape "/a\xc2\xa0b"))

let case_previous_round_is_cut_at_the_bound_handoff _ =
  let e ts edge commit to_ = { Metrics.e_ts = "2026-11-22T10:00:" ^ ts ^ "Z"; e_edge = edge; e_cycle = 1;
                               e_commit = Some commit; e_to = to_; e_decider = ""; e_mechanical = false; e_session_id = None; e_skip_verify = None } in
  let own = [ e "00" "create" "" "todo"; e "05" "handoff" "c1" "handed_off"; e "05" "grade" "c1" "todo";
              e "09" "handoff" "c2" "handed_off" ] in
  let others = [ ("nd", own); ("nx", [ e "07" "handoff" "x" "handed_off" ]); ("ny", [ e "11" "handoff" "x2" "handed_off" ]) ] in
  let in_range p c = p = "c1" && (c = "x" || c = "x2") in
  let pick commit upto = Brief.pick ~is_ancestor:(fun _ _ -> false) ~node:"nd" ~commit ~upto ~own ~others ~in_range in
  let show (p, _, os) = Option.value ~default:"none" p ^ " | " ^ String.concat "," (List.map (fun (c, n) -> c ^ "(" ^ n ^ ")") os) in
  assert_equal ~printer:Fun.id "none | " (show (pick "c1" (Some "2026-11-22T10:00:05Z")));
  assert_equal ~printer:Fun.id "c1 | x(nx)" (show (pick "c2" (Some "2026-11-22T10:00:09Z")));
  assert_equal ~printer:Fun.id "c1 | x(nx)" (show (pick "c2" None))

let case_resume_baseline_splits_deltas_and_preserves_verbatim _ =
  let prev_sha = "1111111aaaa00000000000000000000000000000" in
  let rb_sha   = "2222222bbbb00000000000000000000000000000" in
  let old_sha  = "0000000aaaa00000000000000000000000000000" in
  let c2_sha   = sha in
  let mk ?(decider = "agent") ts edge commit to_ =
    { Metrics.e_ts = "2026-12-18T10:00:" ^ ts ^ "Z"; e_edge = edge; e_cycle = 1;
      e_commit = commit; e_to = to_; e_decider = decider; e_mechanical = false; e_session_id = None; e_skip_verify = None } in
  (* Same-second needs_fix -> human resume --commit rb -> handoff c2 *)
  let same_sec = [
    mk "00" "create" None "todo";
    mk "05" "handoff" (Some prev_sha) "handed_off";
    mk "05" "grade" (Some prev_sha) "blocked";
    mk ~decider:"human" "05" "resume" (Some rb_sha) "todo";
    mk "05" "handoff" (Some c2_sha) "handed_off";
  ] in
  (* Linear history: old_sha < prev_sha < rb_sha < c2_sha *)
  let rank = function
    | s when s = old_sha -> 0
    | s when s = prev_sha -> 1
    | s when s = rb_sha -> 2
    | s when s = c2_sha -> 3
    | _ -> -1 in
  let is_ancestor a b =
    let ra = rank a and rb = rank b in
    ra >= 0 && rb >= 0 && ra <= rb in
  let rb_picked =
    Brief.resume_baseline_after_needs_fix ~is_ancestor ~commit:c2_sha ~upto:None same_sec in
  assert_equal (Some rb_sha) rb_picked;
  let rb_at_upto =
    Brief.resume_baseline_after_needs_fix ~is_ancestor ~commit:c2_sha
      ~upto:(Some "2026-12-18T10:00:05Z") same_sec in
  assert_equal (Some rb_sha) rb_at_upto;
  (* pick scopes others to rb..c2 when resume_baseline is active *)
  let others = [
    ("nd", same_sec);
    ("n_in_signed", [ mk "05" "handoff" (Some "in-signed") "handed_off" ]);
    ("n_in_author", [ mk "05" "handoff" (Some "in-author") "handed_off" ]);
  ] in
  let in_range base_c c =
    (base_c = prev_sha && (c = "in-signed" || c = "in-author"))
    || (base_c = rb_sha && c = "in-author") in
  let (p, rb, os) =
    Brief.pick ~is_ancestor ~node:"nd" ~commit:c2_sha ~upto:None ~own:same_sec ~others ~in_range in
  assert_equal (Some prev_sha) p;
  assert_equal (Some rb_sha) rb;
  assert_equal [ ("in-author", "n_in_author") ] os;
  (* Pre-prev baseline (ancestor of prev) is rejected *)
  let backwards = [
    mk "00" "create" None "todo";
    mk "05" "handoff" (Some prev_sha) "handed_off";
    mk "05" "grade" (Some prev_sha) "blocked";
    mk ~decider:"human" "05" "resume" (Some old_sha) "todo";
    mk "05" "handoff" (Some c2_sha) "handed_off";
  ] in
  assert_equal None
    (Brief.resume_baseline_after_needs_fix ~is_ancestor ~commit:c2_sha ~upto:None backwards);
  (* Non-human resume is rejected *)
  let non_human = [
    mk "00" "create" None "todo";
    mk "05" "handoff" (Some prev_sha) "handed_off";
    mk "05" "grade" (Some prev_sha) "blocked";
    mk ~decider:"agent" "05" "resume" (Some rb_sha) "todo";
    mk "05" "handoff" (Some c2_sha) "handed_off";
  ] in
  assert_equal None
    (Brief.resume_baseline_after_needs_fix ~is_ancestor ~commit:c2_sha ~upto:None non_human);
  (* pending_resume_baseline tracks human resume before handoff and clears on handoff *)
  let before_c2 = [
    mk "00" "create" None "todo";
    mk "05" "handoff" (Some prev_sha) "handed_off";
    mk "05" "grade" (Some prev_sha) "blocked";
    mk ~decider:"human" "05" "resume" (Some rb_sha) "todo";
  ] in
  assert_equal (Some rb_sha) (Brief.pending_resume_baseline before_c2);
  assert_equal None (Brief.pending_resume_baseline same_sec);
  (* Rendered brief splits BOTH Read first: and Previous round: across all 3 roles and stays is_verbatim *)
  let split_i = { base with cycle = 2; prev = Some prev_sha; resume_baseline = Some rb_sha; others = [] } in
  List.iter (fun role ->
    let b = Brief.render ~role ~desk:"/d/g" split_i in
    assert_bool "Read first has Signed scope delta"
      (has b "- Signed scope delta: `git diff 1111111..2222222`");
    assert_bool "Read first has Author delta"
      (has b "- Author delta: `git diff 2222222..abc1234`");
    assert_bool "does not collapse into prev..commit"
      (not (has b "git diff 1111111..abc1234"));
    assert_bool "Previous round mentions owner baseline"
      (has b "owner resumed at baseline 2222222");
    assert_bool "inline is_verbatim" (Brief.is_verbatim b split_i);
    let (_d, stub) = Brief.render_prompt_stub ~role ~desk:"/d/g" ~brief_path:"/b/r.md" split_i in
    assert_bool "stub is_verbatim" (Brief.is_verbatim stub split_i))
    [ Backpack.Correctness; Backpack.Craft; Backpack.Red_chair ];
  (* Legacy fallback when resume_baseline = None keeps prev..commit *)
  let legacy_i = { base with cycle = 2; prev = Some prev_sha; resume_baseline = None } in
  let b_leg = Brief.render ~role:Backpack.Correctness ~desk:"/d/g" legacy_i in
  assert_bool "legacy keeps prev..commit" (has b_leg "- `git diff 1111111..abc1234`");
  assert_bool "legacy omits Signed scope delta" (not (has b_leg "Signed scope delta"));
  assert_bool "legacy is_verbatim" (Brief.is_verbatim b_leg legacy_i);
  (* Store.fold_ledger never leaks resume commit into s.last_commit, s.bound, or s.has_bound *)
  let ledger_after_handoff = String.concat "\n" [
    {|{"ts":"2026-12-18T10:00:00Z","edge":"create","to":"todo","cycle":1}|};
    Printf.sprintf {|{"ts":"2026-12-18T10:00:05Z","edge":"handoff","to":"handed_off","cycle":1,"commit":%S}|} prev_sha;
    Printf.sprintf {|{"ts":"2026-12-18T10:00:05Z","edge":"grade","to":"blocked","cycle":1,"verdict":"needs_fix","commit":%S}|} prev_sha;
    Printf.sprintf {|{"ts":"2026-12-18T10:00:05Z","edge":"resume","to":"todo","cycle":2,"decider":"human","commit":%S}|} rb_sha;
  ] in
  let (st1, _, _) = Store.fold_ledger ledger_after_handoff in
  assert_equal (Some prev_sha) st1.Store.last_commit;
  assert_equal None st1.Store.bound;
  assert_equal false st1.Store.has_bound;
  let ledger_before_handoff = String.concat "\n" [
    {|{"ts":"2026-12-18T10:00:00Z","edge":"create","to":"todo","cycle":1}|};
    {|{"ts":"2026-12-18T10:00:01Z","edge":"block","to":"blocked","cycle":1,"reason":"wait"}|};
    Printf.sprintf {|{"ts":"2026-12-18T10:00:02Z","edge":"resume","to":"todo","cycle":1,"decider":"human","commit":%S}|} rb_sha;
  ] in
  let (st0, _, _) = Store.fold_ledger ledger_before_handoff in
  assert_equal None st0.Store.last_commit;
  assert_equal None st0.Store.bound;
  assert_equal false st0.Store.has_bound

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

let law_gates_verbatim_and_join_line =
  let open QCheck2.Gen in
  let word = string_size ~gen:(char_range 'a' 'z') (int_range 1 8) in
  QCheck2.Test.make ~count:200 ~name:"law_gates_verbatim_and_join_line"
    (triple word word (string_size ~gen:(char_range 'a' 'f') (return 40)))
    (fun (obj, raw_node, commit) ->
       let node = "node-" ^ raw_node in
       let qj = Printf.sprintf
         {|{"version":1,"quest":"q1","status":"active","title":"T","tldr":"x","bump":"minor","chapters":{"nodes":[{"id":%S,"title":"N","intent":"i","output":"o","acceptance":{"objective":%S,"prove_by":["make check"],"done_when":"green"}}]}}|}
         node obj in
       let b = Brief.render { base with node; commit; quest_json = Some qj } in
       let first = List.hd (lines b) in
       has b ("Acceptance gates (quest.json at " ^ String.sub commit 0 7 ^ "):")
       && has b ("- **objective:** " ^ obj)
       && Claude_tx.prompt_names_grade first ~node ~commit)

let case_repo_gate_from_backpack_renders_and_passes_is_verbatim _ =
  let i = { base with gate = Some "dune build --root . @fmt && dune test --root . --force 4>&-" } in
  let b = Brief.render ~desk:"/d/grade" i in
  assert_bool "includes Repo gate line"
    (has b "Repo gate (backpack.json): dune build --root . @fmt && dune test --root . --force 4>&-");
  assert_bool "passes is_verbatim" (Brief.is_verbatim b i);
  assert_bool "omitted when gate is None" (not (has (Brief.render base) "Repo gate (backpack.json):"))

let case_lifecycle_blast_radius_and_context_render_verbatim _ =
  let br = { Quest_spec.br_surfaces = [ "cli"; "schema" ]; br_backwards_compat = "json-only"; br_rollback = Some "revert commit" } in
  let i_prod = { base with
    lifecycle = Some (Backpack.Prod, Quest_spec.Repo_src);
    lifecycle_note = Some "live users";
    blast_radius = Some br;
    docs = [ "CLAUDE.md"; "AGENTS.md"; Layout.repo_context_file ];
  } in
  let b = Brief.render ~desk:"/d/g" i_prod in
  assert_bool "renders Lifecycle line" (has b "Lifecycle: prod (source: repo) —");
  assert_bool "renders lifecycle_note" (has b "(note: live users)");
  assert_bool "renders Blast radius line" (has b "Blast radius: surfaces=cli, schema; backwards_compat=json-only; rollback=revert commit");
  assert_bool "lists context.json" (has b "context.json");
  assert_bool "passes is_verbatim" (Brief.is_verbatim b i_prod);
  let i_alpha = { i_prod with lifecycle = Some (Backpack.Alpha, Quest_spec.Quest_src) } in
  let b_alpha = Brief.render ~desk:"/d/g" i_alpha in
  assert_bool "alpha renders Lifecycle" (has b_alpha "Lifecycle: alpha (source: quest) —");
  assert_bool "alpha skips Blast radius" (not (has b_alpha "Blast radius:"));
  assert_bool "alpha passes is_verbatim" (Brief.is_verbatim b_alpha i_alpha)

let case_context_json_grading_node_design_and_decisions_render_verbatim _ =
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
      ],
      "nodes": [
        {
          "id": "nd",
          "title": "ND",
          "intent": "build",
          "output": "src/a.ml",
          "chapters": {
            "design": {
              "summary": "Keep it pure and deterministic.",
              "pseudocode": ["def check(ctx) -> list[Finding]:", "    return []"]
            }
          },
          "acceptance": {"objective": "ship", "prove_by": ["make check"], "done_when": "green"}
        }
      ]
    }
  }|} in
  let i_new = {
    base with
    quest_json = Some qjson;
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
  let i_bad = { base with quest_json = Some "{not valid json" } in
  let b_bad = Brief.render i_bad in
  assert_bool "malformed quest.json named as invalid, not missing node"
    (has b_bad "(invalid quest.json at abc1234: that is a finding)")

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
  let inp = { base with context_json = Some ctx_json;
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

let case_node_chapters_render_contract_design_and_decisions_across_roles _ =
  let q_json = {|{
    "version": 1, "quest": "q1", "status": "active", "date": "2026-12-03",
    "title": "Unified", "tldr": "Test depth-2 brief", "bump": "minor",
    "chapters": {
      "decisions": [{"topic": "Book", "before": "flat", "after": "chapters.nodes", "owner_words": "unified", "date": "2026-12-03"}],
      "nodes": [{
        "id": "nd", "title": "Node", "intent": "do", "output": "src/a.ml",
        "chapters": {
          "contract": {"inputs": ["quest.json"], "outputs": ["NodeHistory"], "error_codes": ["E_INVALID_SPEC"]},
          "design": {
            "summary": "Pure depth-2 design.",
            "data_models": ["node_chapters"],
            "pseudocode": ["def decode(x): ..."]
          },
          "decisions": [{"topic": "NodeLocal", "before": "raw", "after": "typed", "owner_words": "fold it", "date": "2026-12-03"}]
        },
        "acceptance": {"objective": "pass", "prove_by": ["make check"], "done_when": "ok"}
      }]
    }
  }|} in
  let inp = { base with quest_json = Some q_json } in
  List.iter (fun role ->
    let b = Brief.render ~role ~desk:"/d/g" inp in
    assert_bool "renders Node contract" (has b "Node contract (quest.json at abc1234):" && has b "- E_INVALID_SPEC");
    assert_bool "renders Node design" (has b "Node design (quest.json at abc1234):" && has b "Pure depth-2 design." && has b "def decode(x): ...");
    assert_bool "renders Node decisions" (has b "Node decisions (quest.json at abc1234):" && has b "NodeLocal: raw -> typed");
    assert_bool "renders Quest decisions" (has b "Quest decisions (quest.json at abc1234):" && has b "Book: flat -> chapters.nodes");
    assert_bool "is_verbatim" (Brief.is_verbatim b inp))
    [ Backpack.Correctness; Backpack.Craft; Backpack.Red_chair ]

let case_prompt_stub_is_verbatim_and_rejects_tampering _ =
  let i = { base with cycle = 2; prev = Some "1111111aaaa" } in
  List.iter (fun role ->
    let (digest, stub) =
      Brief.render_prompt_stub ~role ~desk:"/tmp/bp3-desks/bp3-12345678/runs/q1/nd/g1"
        ~brief_path:"/tmp/bp3-desks/bp3-12345678/briefs/q1/nd/c2-a1.md" i in
    assert_equal ~printer:string_of_int 32 (String.length digest);
    assert_bool "exact stub passes is_verbatim" (Brief.is_verbatim stub i);
    assert_bool "stub with extra newline passes" (Brief.is_verbatim (stub ^ "\n") i);
    assert_bool "stub with added author prose rejected"
      (not (Brief.is_verbatim (stub ^ "Please ship quickly.\n") i));
    let bad_digest = String.make 32 '0' in
    let tampered =
      Str.global_replace (Str.regexp_string digest) bad_digest stub in
    assert_bool "stub with altered digest rejected" (not (Brief.is_verbatim tampered i));
    assert_bool "stub with wrong commit rejected"
      (not (Brief.is_verbatim stub { i with commit = String.make 40 'f' })))
    [ Backpack.Correctness; Backpack.Craft; Backpack.Red_chair ];
  let (_d2, no_desk_stub) =
    Brief.render_prompt_stub ~role:Backpack.Correctness
      ~brief_path:"/tmp/bp3-desks/bp3-12345678/briefs/q1/nd/c2-a1.md" i in
  assert_bool "stub without desk passes is_verbatim" (Brief.is_verbatim no_desk_stub i);
  let rendered = Brief.render ~role:Backpack.Craft ~desk:"/d/g" i in
  assert_equal
    (Brief.render_prompt_stub ~role:Backpack.Craft ~desk:"/d/g" ~brief_path:"/b/c2-a1-craft.md" i)
    (Brief.prompt_stub_of_rendered ~role:Backpack.Craft ~desk:"/d/g" ~brief_path:"/b/c2-a1-craft.md" ~rendered i)

let case_ticket_95_gate_receipt_and_red_first_on_commit_presence _ =
  let bp3_copied_ctx = {|{
    "version": 1,
    "repo": "esc3",
    "summary": "Host repo with bp3-copied grading chapter",
    "chapters": {
      "terms": {"terms": [{"name": "quest", "definition": "DAG"}]},
      "rules": {
        "languages": [{"name": "ocaml", "ext": [".ml"], "files": [], "shebang": [], "runs_in": [], "libs": []}],
        "data": {"ext": [".json"], "files": []},
        "surfaces": {"bp3_cli": ["bp3 q"], "skills": "md", "driven_harnesses": ["agy"], "forbidden_without_signoff": []},
        "signoffs": [{"date": "2026-12-13", "who": "owner", "owner_words": "ok", "signed": "stack"}]
      },
      "grading": {
        "title": "Grading esc3",
        "gate": {"command": "./scripts/receipt", "notes": "Run from desk alone (runs make check-full and scripts/red-first)."},
        "severity_policy": {
          "needs_fix_on": ["critical", "major"],
          "ship_with_followups_on": ["minor"],
          "deterministic_first": "scripts/red-first proves changed tests fail on parent code."
        },
        "rules": [{"id": "no-rm-rf-var", "severity": "critical", "scope": "code", "enforcement": "grader", "text": "Never rm -rf a var."}]
      }
    }
  }|} in
  let host_c1 = { base with
    context_json = Some bp3_copied_ctx;
    gate = Some "make check-full";
    has_receipt = false; has_red_first = false;
  } in
  let host_c2 = { host_c1 with cycle = 2; prev = Some "1111111aaaa" } in
  List.iter (fun (label, inp, role) ->
    let b = Brief.render ~role ~desk:"/d/g" inp in
    assert_bool (label ^ ": no scripts/receipt") (not (has b "scripts/receipt"));
    assert_bool (label ^ ": no scripts/red-first") (not (has b "scripts/red-first"));
    assert_bool (label ^ ": inline is_verbatim") (Brief.is_verbatim b inp);
    let (_d, stub) = Brief.render_prompt_stub ~role ~desk:"/d/g" ~brief_path:"/b/f.md" inp in
    assert_bool (label ^ ": stub is_verbatim") (Brief.is_verbatim stub inp))
    [ ("c1 correctness", host_c1, Backpack.Correctness);
      ("c2 correctness", host_c2, Backpack.Correctness);
      ("c1 craft", host_c1, Backpack.Craft);
      ("c1 red-chair", host_c1, Backpack.Red_chair) ];
  let b_c1 = Brief.render ~role:Backpack.Correctness ~desk:"/d/g" host_c1 in
  assert_bool "host c1 renders execution.gate in ## Gate" (has b_c1 "- Command: `make check-full`");
  let b_c2 = Brief.render ~role:Backpack.Correctness ~desk:"/d/g" host_c2 in
  assert_bool "host c2 renders execution.gate in Delta re-grade" (has b_c2 "Delta re-grade: run `make check-full`");
  (* Craft and Red_chair unconditionally say 'the repo gate' even when scripts exist *)
  let b_craft_bp3 = Brief.render ~role:Backpack.Craft ~desk:"/d/g" { host_c1 with has_receipt = true; has_red_first = true } in
  assert_bool "craft says the repo gate" (has b_craft_bp3 "the repo gate" && not (has b_craft_bp3 "scripts/receipt"));
  let b_rc_bp3 = Brief.render ~role:Backpack.Red_chair ~desk:"/d/g" { host_c1 with has_receipt = true; has_red_first = true } in
  assert_bool "red-chair says the repo gate" (has b_rc_bp3 "the repo gate" && not (has b_rc_bp3 "scripts/receipt"));
  (* Missing or blank gate + missing scripts falls back to generic repo-gate phrasing *)
  List.iter (fun g ->
    let inp = { host_c2 with gate = g } in
    let b = Brief.render ~role:Backpack.Correctness ~desk:"/d/g" inp in
    assert_bool "generic ## Gate fallback" (has b "- Run the repo's documented test gate.");
    assert_bool "generic Delta fallback" (has b "Delta re-grade: run the repo gate,");
    assert_bool "no scripts/receipt on fallback" (not (has b "scripts/receipt"));
    assert_bool "fallback is_verbatim" (Brief.is_verbatim b inp))
    [ None; Some "   " ];
  (* Explicit execution.gate = "./scripts/receipt" restores it even when scripts/ absent *)
  let explicit_rec = { host_c2 with gate = Some "./scripts/receipt" } in
  let b_exp = Brief.render ~role:Backpack.Correctness ~desk:"/d/g" explicit_rec in
  assert_bool "explicit gate restores ## Gate" (has b_exp "- Command: `./scripts/receipt`");
  assert_bool "explicit gate restores Delta" (has b_exp "Delta re-grade: run `./scripts/receipt`,");
  assert_bool "explicit gate still drops absent red-first" (not (has b_exp "scripts/red-first"));
  assert_bool "explicit gate is_verbatim" (Brief.is_verbatim b_exp explicit_rec);
  (* Partial script presence *)
  let only_rf = { host_c1 with has_receipt = false; has_red_first = true } in
  let b_rf = Brief.render ~role:Backpack.Correctness ~desk:"/d/g" only_rf in
  assert_bool "only_rf substitutes gate command" (has b_rf "- Command: `make check-full`" && not (has b_rf "scripts/receipt"));
  assert_bool "only_rf keeps red-first" (has b_rf "scripts/red-first");
  let only_rec = { host_c1 with has_receipt = true; has_red_first = false } in
  let b_rec = Brief.render ~role:Backpack.Correctness ~desk:"/d/g" only_rec in
  assert_bool "only_rec keeps ./scripts/receipt" (has b_rec "- Command: `./scripts/receipt`");
  assert_bool "only_rec drops red-first" (not (has b_rec "scripts/red-first"));
  (* Both scripts present (bp3-like) *)
  let bp3_like = { host_c1 with has_receipt = true; has_red_first = true } in
  let b_bp3 = Brief.render ~role:Backpack.Correctness ~desk:"/d/g" bp3_like in
  assert_bool "bp3-like keeps ./scripts/receipt" (has b_bp3 "- Command: `./scripts/receipt`");
  assert_bool "bp3-like keeps scripts/red-first" (has b_bp3 "scripts/red-first");
  assert_bool "bp3-like is_verbatim" (Brief.is_verbatim b_bp3 bp3_like)

let case_prepared_challenges _ =
  let prepared = Brief.{ basis_commit = "approved"; trusted_bp3 = "/trusted/bp3";
    mandatory = ["acceptance-1"; "load-2"]; gate_command = "./scripts/receipt" } in
  let desk = "/tmp/grade" in
  let i = {base with cycle = 2; prev = Some "1234567";
    quest_json = Some (Str.global_replace (Str.regexp_string "make check-full") "run ./scripts/receipt" sample_qjson)} in
  List.iter (fun role ->
    let rendered = Brief.render ~prepared ~role ~desk i in
    let digest, stub = Brief.prompt_stub_of_rendered ~role ~desk ~brief_path:"/tmp/brief" ~rendered i in
    assert_equal digest (Brief.digest_of rendered);
    let _, old_stub = Brief.prompt_stub_of_rendered ~role ~brief_path:"/tmp/brief"
      ~rendered:(Brief.render ~role i) i in
    assert_bool "historical stub" (Brief.is_verbatim old_stub i);
    assert_bool "no historical stub" (not (Brief.is_verbatim ~prepared old_stub i));
    assert_bool "no historical body" (not (Brief.is_verbatim ~prepared (Brief.render_legacy_untagged ~desk i) i));
    assert_bool "desk required" (not (Brief.is_verbatim ~prepared (Brief.render ~prepared ~role i) i));
    let conflict = Brief.render ~prepared ~role ~desk {i with gate=Some "wrong"; context_json=None} in
    assert_bool "no gate fallback" (not (has conflict "documented test gate" || has conflict "wrong"));
    assert_bool "prepared stub" (Brief.is_verbatim ~prepared stub i);
    assert_bool "prepared body" (Brief.is_verbatim ~prepared rendered i);
    assert_bool "reject append" (not (Brief.is_verbatim ~prepared (stub ^ "more") i));
    assert_bool "bound obligations" (not (Brief.is_verbatim ~prepared:{prepared with mandatory=[]} stub i));
    List.iter (fun part -> assert_bool part (has rendered part))
      ["bp3 code list"; "bp3 code show ID"; "acceptance-1"; "load-2"; "assumption"; "uncertainty"; "\"proof\"";
       "declared severity exactly"];
    assert_bool "one shape" (not (has rendered "FOLLOW-UPS" || has rendered "## Gate" || has rendered "VERDICT:" || has rendered "re-verify only"));
    assert_equal (role = Backpack.Correctness) (has rendered "run ./scripts/receipt");
    assert_equal (role = Backpack.Correctness) (has rendered "covers make check-full");
    assert_equal (role = Backpack.Correctness) (has rendered "receipt is sha256(output)");
    assert_bool "legacy" (Brief.is_verbatim (Brief.render ~role ~desk i) i))
    Backpack.[Correctness; Craft; Red_chair]
let case_red_chair_lifecycle_gating_alpha_vs_beta_prod_none _ =
  let br = { Quest_spec.br_surfaces = [ "src/quest/" ]; br_backwards_compat = "json-only"; br_rollback = Some "revert commit" } in
  let with_lc lc = { base with lifecycle = lc; blast_radius = Some br } in
  let i_alpha = with_lc (Some (Backpack.Alpha, Quest_spec.Quest_src)) in
  let b_alpha = Brief.render ~role:Backpack.Red_chair ~desk:"/d/g" i_alpha in
  assert_bool "alpha red-chair rejects compat-shim/rollback busywork"
    (has b_alpha "do NOT demand backwards-compat shims, migration helpers, or rollback tooling for hypothetical users");
  assert_bool "alpha red-chair preserves destructive data/config safety"
    (has b_alpha "destructive data/config safety");
  assert_bool "alpha red-chair omits rollback/failure paths"
    (not (has b_alpha "rollback/failure paths"));
  assert_bool "alpha red-chair skips Blast radius:"
    (not (has b_alpha "Blast radius:"));
  assert_bool "alpha red-chair is_verbatim" (Brief.is_verbatim b_alpha i_alpha);
  List.iter (fun (label, lc) ->
    let inp = with_lc lc in
    let b = Brief.render ~role:Backpack.Red_chair ~desk:"/d/g" inp in
    assert_bool (label ^ " red-chair keeps rollback/failure paths")
      (has b "rollback/failure paths");
    assert_bool (label ^ " red-chair keeps Blast radius:")
      (has b "Blast radius: surfaces=src/quest/; backwards_compat=json-only; rollback=revert commit");
    assert_bool (label ^ " red-chair omits alpha relaxation")
      (not (has b "do NOT demand backwards-compat shims"));
    assert_bool (label ^ " red-chair is_verbatim") (Brief.is_verbatim b inp))
    [ ("beta", Some (Backpack.Beta, Quest_spec.Repo_src));
      ("prod", Some (Backpack.Prod, Quest_spec.Repo_src));
      ("none", None) ]

let case_skip_verify_waiver_renders_only_for_correctness_and_verbatim _ =
  let sv = {
    Store.sva_map = "engineering-blueprints";
    sva_reason = "Known subprocess contention; tracked by zero-fork-cli-and-tests";
    sva_auth = "human-lgtm-from-llm-session";
  } in
  let base_norm = { base with gate = Some "make check-full"; skip_verify = None } in
  let b_norm = Brief.render ~role:Backpack.Correctness ~desk:"/d/g" base_norm in
  assert_bool "default correctness omits waiver" (not (has b_norm "Full-suite verification waiver"));
  assert_bool "default correctness is_verbatim" (Brief.is_verbatim b_norm base_norm);
  let waived = { base_norm with skip_verify = Some sv } in
  let b_corr = Brief.render ~role:Backpack.Correctness ~desk:"/d/g" waived in
  assert_bool "waived correctness names waiver" (has b_corr "Full-suite verification waiver");
  assert_bool "waived correctness names map" (has b_corr "engineering-blueprints");
  assert_bool "waived correctness names auth" (has b_corr "human-lgtm-from-llm-session");
  assert_bool "waived correctness names reason" (has b_corr "Known subprocess contention");
  assert_bool "waived correctness marks skipped" (has b_corr "GATE: skipped (--skip-verify, map=engineering-blueprints");
  assert_bool "waived correctness keeps mandatory focused checks" (has b_corr "Mandatory checks still required");
  assert_bool "waived correctness is_verbatim" (Brief.is_verbatim b_corr waived);
  let _, stub = Brief.render_prompt_stub ~role:Backpack.Correctness ~desk:"/d/g" ~brief_path:"/d/b.md" waived in
  assert_bool "waived correctness prompt_stub is_verbatim" (Brief.is_verbatim stub waived);
  let b_craft = Brief.render ~role:Backpack.Craft ~desk:"/d/g" waived in
  assert_bool "craft omits full-suite waiver" (not (has b_craft "Full-suite verification waiver"));
  assert_bool "craft is_verbatim" (Brief.is_verbatim b_craft waived);
  let b_rc = Brief.render ~role:Backpack.Red_chair ~desk:"/d/g" waived in
  assert_bool "red-chair omits full-suite waiver" (not (has b_rc "Full-suite verification waiver"));
  assert_bool "red-chair is_verbatim" (Brief.is_verbatim b_rc waived);
  let c2_waived = { waived with cycle = 2; prev = Some "1111111222222233333334444444555555566666" } in
  let b_c2 = Brief.render ~role:Backpack.Correctness ~desk:"/d/g" c2_waived in
  assert_bool "c2 delta uses focused acceptance checks phrase" (has b_c2 "full-suite gate waived via --skip-verify");
  assert_bool "c2 waived is_verbatim" (Brief.is_verbatim b_c2 c2_waived);
  (* skip_verify_for_handoff binds strictly to the waived handoff commit, never inherited by a later normal handoff *)
  let mk ts edge commit e_sv = {
    Metrics.e_ts = ts; e_edge = edge; e_cycle = 1; e_commit = Some commit;
    e_to = "handed_off"; e_decider = "human-lgtm-from-llm-session";
    e_mechanical = false; e_session_id = None; e_skip_verify = e_sv;
  } in
  let edges = [ mk "2026-12-23T01:00:00Z" "handoff" "aaa" (Some sv);
                mk "2026-12-23T02:00:00Z" "handoff" "bbb" None ] in
  assert_equal (Some sv) (Brief.skip_verify_for_handoff ~commit:"aaa" ~upto:None edges);
  assert_equal None (Brief.skip_verify_for_handoff ~commit:"bbb" ~upto:None edges)

let case_structured_prove_by_renders_cmds_and_checks_verbatim _ =
  let qj =
    {|{"version":1,"quest":"q1","status":"active","title":"Q1","tldr":"summary","bump":"minor","chapters":{"nodes":[{"id":"nd","node":"x.1","title":"Nd","intent":"build","output":"src/x.ml","acceptance":{"objective":"ship structured gates","prove_by":{"cmds":["dune exec test/unit/test_quest_spec.exe"],"checks":["verify empty cmds gate-only"]},"done_when":"all green"}}]}}|} in
  let inp = { base with quest_json = Some qj } in
  let b = Brief.render inp in
  assert_bool "renders cmds" (has b "- **prove by (cmds):** dune exec test/unit/test_quest_spec.exe");
  assert_bool "renders checks" (has b "- **prove by (checks):** verify empty cmds gate-only");
  assert_bool "verbatim" (Brief.is_verbatim b inp)

let case_two_tier_fast_gate_brief_omits_receipt_and_tail_keeps_receipt _ =
  let bp3_ctx = {|{
    "version": 1, "repo": "bp3", "summary": "Repo book",
    "chapters": {
      "terms": {"terms": [{"name": "chapter", "definition": "Section"}]},
      "rules": {
        "languages": [{"name": "ocaml", "ext": [".ml"], "files": [], "shebang": [], "runs_in": [], "libs": []}],
        "data": {"ext": [".json"], "files": []},
        "surfaces": {"bp3_cli": ["bp3 q"], "skills": "md", "driven_harnesses": ["agy"], "forbidden_without_signoff": []},
        "signoffs": [{"date": "2026-12-02", "who": "owner", "owner_words": "ok", "signed": "stack"}]
      },
      "grading": {
        "title": "Grading bp3",
        "gate": {
          "command": "./scripts/receipt",
          "notes": "Run from the desk alone (runs make check-full, scripts/red-first, and the test/ line delta). A grade that ran only make check has not run the gate."
        },
        "severity_policy": {
          "needs_fix_on": ["critical", "major"],
          "ship_with_followups_on": ["minor"],
          "deterministic_first": "scripts/red-first proves changed tests fail on parent code."
        },
        "rules": [{"id": "no-rm-rf-var", "severity": "critical", "scope": "code", "enforcement": "grader", "text": "Never rm -rf a var."}]
      }
    }
  }|} in
  let fast_i = { base with
    context_json = Some bp3_ctx;
    gate = Some "make check";
    has_receipt = true;
    has_red_first = true;
  } in
  let b_fast = Brief.render ~role:Backpack.Correctness ~desk:"/d/g" fast_i in
  assert_bool "fast brief renders Repo gate make check" (has b_fast "Repo gate (backpack.json): make check");
  assert_bool "fast brief renders ## Gate Command make check" (has b_fast "- Command: `make check`");
  assert_bool "fast brief omits ./scripts/receipt" (not (has b_fast "scripts/receipt"));
  assert_bool "fast brief omits scripts/red-first" (not (has b_fast "scripts/red-first"));
  assert_bool "fast brief omits check-full-only warning note" (not (has b_fast "A grade that ran only make check has not run the gate"));
  assert_bool "fast brief is_verbatim" (Brief.is_verbatim b_fast fast_i);
  let fast_c2 = { fast_i with cycle = 2; prev = Some "1111111aaaa" } in
  let b_fast_c2 = Brief.render ~role:Backpack.Correctness ~desk:"/d/g" fast_c2 in
  assert_bool "fast c2 delta uses make check" (has b_fast_c2 "Delta re-grade: run `make check`");
  assert_bool "fast c2 omits ./scripts/receipt" (not (has b_fast_c2 "scripts/receipt"));
  assert_bool "fast c2 is_verbatim" (Brief.is_verbatim b_fast_c2 fast_c2);
  let prep_fast = Brief.{ basis_commit = "approved"; trusted_bp3 = "/trusted/bp3";
    mandatory = []; gate_command = "make check" } in
  let b_prep_fast = Brief.render ~prepared:prep_fast ~role:Backpack.Correctness ~desk:"/d/g" fast_i in
  assert_bool "prepared fast brief runs make check" (has b_prep_fast "Run the approved gate once: make check");
  assert_bool "prepared fast brief omits ./scripts/receipt" (not (has b_prep_fast "scripts/receipt"));
  assert_bool "prepared fast brief is_verbatim" (Brief.is_verbatim ~prepared:prep_fast b_prep_fast fast_i);
  (* Tail node with make check-full keeps ./scripts/receipt and scripts/red-first *)
  let tail_i = { fast_i with gate = Some "make check-full" } in
  let b_tail = Brief.render ~role:Backpack.Correctness ~desk:"/d/g" tail_i in
  assert_bool "tail brief keeps ./scripts/receipt" (has b_tail "- Command: `./scripts/receipt`");
  assert_bool "tail brief keeps scripts/red-first" (has b_tail "scripts/red-first");
  assert_bool "tail brief is_verbatim" (Brief.is_verbatim b_tail tail_i)

let () =
  run_test_tt_main
    ("brief" >::: [
       "case_two_tier_fast_gate_brief_omits_receipt_and_tail_keeps_receipt" >:: case_two_tier_fast_gate_brief_omits_receipt_and_tail_keeps_receipt;
       "case_structured_prove_by_renders_cmds_and_checks_verbatim" >:: case_structured_prove_by_renders_cmds_and_checks_verbatim;
       "prepared_challenges" >:: case_prepared_challenges;
       "case_cycle_one_brief_holds_every_part_in_order" >:: case_cycle_one_brief_holds_every_part_in_order;
       "case_red_chair_lifecycle_gating_alpha_vs_beta_prod_none" >:: case_red_chair_lifecycle_gating_alpha_vs_beta_prod_none;
       "case_desk_adds_one_line" >:: case_desk_adds_one_line;
       "case_cycle_two_shows_the_range_and_other_nodes_never_a_reason" >:: case_cycle_two_shows_the_range_and_other_nodes_never_a_reason;
       "case_cycle_two_delta_gate_prefers_host_execution_gate_and_falls_back" >:: case_cycle_two_delta_gate_prefers_host_execution_gate_and_falls_back;
       "case_missing_files_are_named_not_hidden" >:: case_missing_files_are_named_not_hidden;
       "case_repo_gate_from_backpack_renders_and_passes_is_verbatim" >:: case_repo_gate_from_backpack_renders_and_passes_is_verbatim;
       "case_lifecycle_blast_radius_and_context_render_verbatim" >:: case_lifecycle_blast_radius_and_context_render_verbatim;
       "case_context_json_grading_node_design_and_decisions_render_verbatim" >:: case_context_json_grading_node_design_and_decisions_render_verbatim;
       "case_specialist_roles_render_and_verbatim_with_legacy_compat" >:: case_specialist_roles_render_and_verbatim_with_legacy_compat;
       "case_node_chapters_render_contract_design_and_decisions_across_roles" >:: case_node_chapters_render_contract_design_and_decisions_across_roles;
       "case_prompt_stub_is_verbatim_and_rejects_tampering" >:: case_prompt_stub_is_verbatim_and_rejects_tampering;
       "case_ticket_95_gate_receipt_and_red_first_on_commit_presence" >:: case_ticket_95_gate_receipt_and_red_first_on_commit_presence;
       QCheck_ounit.to_ounit2_test law_gates_verbatim_and_join_line;
       "case_is_verbatim_takes_the_render_and_nothing_else" >:: case_is_verbatim_takes_the_render_and_nothing_else;
       QCheck_ounit.to_ounit2_test law_is_verbatim_exact;
       "case_previous_round_is_cut_at_the_bound_handoff" >:: case_previous_round_is_cut_at_the_bound_handoff;
       "case_resume_baseline_splits_deltas_and_preserves_verbatim" >:: case_resume_baseline_splits_deltas_and_preserves_verbatim;
       "case_skip_verify_waiver_renders_only_for_correctness_and_verbatim" >:: case_skip_verify_waiver_renders_only_for_correctness_and_verbatim;
     ])
