(* Unit + QCheck2 tests for declarative quest.json v1 specs
   (declarative-json-quest-init spec.1, Ticket #12). *)
open OUnit2

let sample_valid = {|
{
  "version": 1,
  "quest": "2026-11-27-demo",
  "title": "Demo JSON quest",
  "tldr": "End-to-end declarative quest test",
  "goal_type": "default",
  "bump": "minor",
  "home_repo": "bp3",
  "depends_on": ["2026-11-23-dag-contracts"],
  "chapters": {
    "nodes": [
      {
        "id": "node-r-1-research",
        "node": "r.1",
        "title": "Research phase",
        "kind": "research",
        "lane": "micro",
        "depends_on": [],
        "intent": "Gather facts",
        "output": "docs/quests/2026-11-27-demo/research/r1/REPORT.md",
        "acceptance": {
          "objective": "Ground downstream spec",
          "prove_by": ["make check-full"],
          "done_when": "report landed",
          "trace": ["$ bp3 q demo n r1 e handoff -> landed"]
        }
      },
      {
        "id": "node-ex-1-probe",
        "node": "ex.1",
        "title": "Explore perf",
        "kind": "explore",
        "lane": "standard",
        "depends_on": ["node-r-1-research"],
        "target": "p99 < 50ms",
        "max_iterations": 2,
        "intent": "Benchmark prototype",
        "output": "docs/quests/2026-11-27-demo/explores/ex1/REPORT.md",
        "acceptance": {
          "objective": "Prove latency bound",
          "prove_by": ["bench.sh", "make check-full"],
          "done_when": "p99 < 50ms or missed reported"
        }
      },
      {
        "id": "node-g-1-gate",
        "node": "g.1",
        "title": "Pick approach",
        "kind": "human-gate",
        "depends_on": ["node-ex-1-probe"],
        "intent": "Owner picks A or B",
        "output": "ledger approval",
        "acceptance": {
          "objective": "Record choice",
          "prove_by": ["bp3 q r"],
          "done_when": "approved"
        }
      },
      {
        "id": "node-c-1-build",
        "node": "c.1",
        "title": "Build feature",
        "kind": "code",
        "depends_on": ["node-g-1-gate"],
        "intent": "Implement chosen approach",
        "output": "src/quest/feature.ml",
        "acceptance": {
          "objective": "Ship feature",
          "prove_by": ["make check-full"],
          "done_when": "all tests green"
        }
      }
    ]
  }
}
|}

let has s sub = Claude_tx.contains s sub

let case_parse_valid_spec_and_render_acceptance _ =
  match Quest_spec.parse_string sample_valid with
  | Error es -> assert_failure ("unexpected errors: " ^ String.concat "; " es)
  | Ok spec ->
      assert_equal 1 spec.version;
      assert_equal "2026-11-27-demo" spec.quest;
      assert_equal "minor" spec.bump;
      assert_equal 4 (List.length (Quest_spec.nodes spec));
      let ex = Option.get (Quest_spec.find_node spec "node-ex-1-probe") in
      assert_equal Store.Explore ex.kind;
      assert_equal "standard" ex.lane;
      assert_equal true ex.lane_explicit;
      assert_equal (Some "p99 < 50ms") ex.target;
      assert_equal (Some 2) ex.max_iterations;
      let r1 = Option.get (Quest_spec.find_node spec "node-r-1-research") in
      assert_equal "micro" r1.lane;
      assert_equal true r1.lane_explicit;
      let r1_alias = Option.get (Quest_spec.find_node spec "r.1") in
      assert_equal r1.id r1_alias.id;
      let c1 = Option.get (Quest_spec.find_node spec "node-c-1-build") in
      assert_equal "standard" c1.lane;
      assert_equal false c1.lane_explicit;
      let acc = Quest_spec.render_acceptance r1 in
      assert_bool "trace included" (has acc "Design trace:" && has acc "$ bp3 q demo n r1 e handoff -> landed");
      assert_bool "objective included" (has acc "- **objective:** Ground downstream spec");
      assert_bool "done_when included" (has acc "- **done when:** report landed");
      let actor_json =
        {|{"version":1,"quest":"2026-11-30-av","title":"AV","tldr":"t","bump":"none","chapters":{"nodes":[{"id":"av-1","title":"Run AV","kind":"human-actor","intent":"Run physical AV check","output":"checked","acceptance":{"objective":"Owner runs AV","prove_by":["manual"],"done_when":"approved"}}]}}|} in
      (match Quest_spec.parse_string actor_json with
       | Error es -> assert_failure ("human-actor spec failed: " ^ String.concat "; " es)
       | Ok aspec ->
           let av = Option.get (Quest_spec.find_node aspec "av-1") in
           assert_equal Store.Human_actor av.kind)

let assert_invalid msg raw want_sub =
  match Quest_spec.parse_string raw with
  | Ok _ -> assert_failure (msg ^ ": expected Error, got Ok")
  | Error es ->
      let joined = String.concat "; " es in
      assert_bool (msg ^ ": got [" ^ joined ^ "] wanting [" ^ want_sub ^ "]") (has joined want_sub)

let case_parse_rejects_malformed_and_invalid_specs _ =
  assert_invalid "malformed" "{broken" "malformed JSON";
  assert_invalid "bad version" {|{"version":2,"quest":"a","title":"t","tldr":"x","bump":"patch","chapters":{"nodes":[]}}|} "unsupported spec version";
  assert_invalid "empty nodes" {|{"version":1,"quest":"a","title":"t","tldr":"x","bump":"patch","chapters":{"nodes":[]}}|} "non-empty array";
  assert_invalid "bad bump" {|{"version":1,"quest":"a","title":"t","tldr":"x","bump":"huge","chapters":{"nodes":[]}}|} "invalid bump";
  assert_invalid "reserved slug" {|{"version":1,"quest":"warden","title":"t","tldr":"x","bump":"patch","chapters":{"nodes":[]}}|} "reserved slug";
  assert_invalid "explore missing target"
    {|{"version":1,"quest":"a","title":"t","tldr":"x","bump":"patch","chapters":{"nodes":[{"id":"ex1","title":"e","kind":"explore","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|}
    "requires non-empty target";
  assert_invalid "explore bad max_iterations"
    {|{"version":1,"quest":"a","title":"t","tldr":"x","bump":"patch","chapters":{"nodes":[{"id":"ex1","title":"e","kind":"explore","target":"fast","max_iterations":0,"intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|}
    "positive integer";
  assert_invalid "duplicate id"
    {|{"version":1,"quest":"a","title":"t","tldr":"x","bump":"patch","chapters":{"nodes":[
       {"id":"n1","title":"1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}},
       {"id":"n1","title":"2","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|}
    "duplicate node id";
  assert_invalid "unknown dep"
    {|{"version":1,"quest":"a","title":"t","tldr":"x","bump":"patch","chapters":{"nodes":[
       {"id":"n1","title":"1","depends_on":["ghost"],"intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|}
    "unknown node ghost";
  assert_invalid "cycle"
    {|{"version":1,"quest":"a","title":"t","tldr":"x","bump":"patch","chapters":{"nodes":[
       {"id":"n1","title":"1","depends_on":["n2"],"intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}},
       {"id":"n2","title":"2","depends_on":["n1"],"intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|}
    "dependency cycle";
  assert_invalid "exp-prefixed cycle"
    {|{"version":1,"quest":"a","title":"t","tldr":"x","bump":"patch","chapters":{"nodes":[
       {"id":"exp-a","title":"1","depends_on":["exp-b"],"intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}},
       {"id":"exp-b","title":"2","depends_on":["exp-a"],"intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|}
    "dependency cycle"

let case_topo_sort_handles_exp_prefixed_ids _ =
  let raw = {|{"version":1,"quest":"a","title":"t","tldr":"x","bump":"patch","chapters":{"nodes":[
    {"id":"node-b","title":"2","depends_on":["exp-a"],"intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}},
    {"id":"exp-a","title":"1","depends_on":[],"intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} in
  match Quest_spec.parse_string raw with
  | Error es -> assert_failure ("unexpected parse error: " ^ String.concat "; " es)
  | Ok spec ->
      (match Quest_spec.topo_sort (Quest_spec.nodes spec) with
       | Error es -> assert_failure ("unexpected topo error: " ^ String.concat "; " es)
       | Ok ordered ->
           assert_equal [ "exp-a"; "node-b" ] (List.map (fun (n : Quest_spec.node_spec) -> n.id) ordered))

let case_json_diff_violations_allows_only_non_self_todo_node_edits _ =
  let states = function
    | "node-r-1-research" -> Some "todo"
    | "node-ex-1-probe" -> Some "landed"
    | "node-g-1-gate" -> Some "todo"
    | "node-c-1-build" -> Some "todo"
    | _ -> None in
  let check before after =
    Quest_spec.json_diff_violations ~quest:"2026-11-27-demo"
      ~self_node:"node-r-1-research" ~node_state_of:states
      ~before_json:(Some before) ~after_json:(Some after) in
  (* Editing downstream todo node c.1 is allowed *)
  let edit_todo = Str.global_replace (Str.regexp_string "Implement chosen approach") "Implement option B with tests" sample_valid in
  assert_equal (Ok ()) (check sample_valid edit_todo);
  (* Editing own node r.1 is refused *)
  let edit_self = Str.global_replace (Str.regexp_string "Gather facts") "Weaken own goal" sample_valid in
  assert_equal (Error ["docs/quests/2026-11-27-demo/quest.json"]) (check sample_valid edit_self);
  (* Editing already-landed node ex.1 is refused *)
  let edit_landed = Str.global_replace (Str.regexp_string "Benchmark prototype") "Rewrite landed history" sample_valid in
  assert_equal (Error ["docs/quests/2026-11-27-demo/quest.json"]) (check sample_valid edit_landed);
  (* Editing quest-level field (bump) is refused *)
  let edit_bump = Str.global_replace (Str.regexp_string {|"bump": "minor"|}) {|"bump": "major"|} sample_valid in
  assert_equal (Error ["docs/quests/2026-11-27-demo/quest.json"]) (check sample_valid edit_bump);
  (* Malformed after_json is refused *)
  assert_equal (Error ["docs/quests/2026-11-27-demo/quest.json"]) (check sample_valid "{broken")

let law_topo_sort_places_every_dep_before_dependent =
  let open QCheck2.Gen in
  let mk_node id deps =
    { Quest_spec.id; node = id; title = id; tldr = None; kind = Store.Code; lane = "standard";
      lane_explicit = true; depends_on = deps; intent = "i"; output = "o";
      acceptance = { objective = "o"; prove_by = { pb_cmds = ["p"]; pb_checks = []; pb_legacy = false }; done_when = "d"; trace = [] };
      target = None; max_iterations = None; notes = []; chapters = None } in
  let dag_gen =
    int_range 1 6 >>= fun n ->
    let ids = List.init n (fun i -> Printf.sprintf "n%d" i) in
    let dep_gens = List.mapi (fun i id ->
      let earlier = List.filteri (fun j _ -> j < i) ids in
      list_size (int_range 0 (List.length earlier)) (oneof_list (if earlier = [] then [""] else earlier))
      >|= fun ds ->
      let ds = List.filter (fun d -> d <> "") ds |> List.sort_uniq String.compare in
      mk_node id ds) ids in
    flatten_list dep_gens >>= fun nodes ->
    (* reverse input order to stress topo_sort *)
    return (List.rev nodes) in
  QCheck2.Test.make ~count:200 ~name:"law_topo_sort_places_every_dep_before_dependent" dag_gen
    (fun nodes ->
       match Quest_spec.topo_sort nodes with
       | Error _ -> false
       | Ok ordered ->
           let idx id =
             let rec go i = function
               | [] -> -1
               | n :: r -> if n.Quest_spec.id = id then i else go (i + 1) r in
             go 0 ordered in
           List.length ordered = List.length nodes
           && List.for_all (fun (n : Quest_spec.node_spec) ->
                List.for_all (fun d -> idx d >= 0 && idx d < idx n.id) n.depends_on) ordered)

let case_lifecycle_resolution_and_blast_radius_gate _ =
  (* Precedence: quest > map > repo; zero silent defaults *)
  assert_equal (Ok (Some (Backpack.Alpha, Quest_spec.Quest_src)))
    (Quest_spec.resolve_lifecycle ~quest_lc:(Some Backpack.Alpha)
       ~map_lcs:[ ("m1", true, Some Backpack.Prod) ] ~repo_lc:(Some Backpack.Beta));
  assert_equal (Ok (Some (Backpack.Alpha, Quest_spec.Map_src)))
    (Quest_spec.resolve_lifecycle ~quest_lc:None
       ~map_lcs:[ ("m1", true, Some Backpack.Alpha) ] ~repo_lc:(Some Backpack.Prod));
  assert_equal (Ok (Some (Backpack.Prod, Quest_spec.Repo_src)))
    (Quest_spec.resolve_lifecycle ~quest_lc:None
       ~map_lcs:[ ("m1", true, None) ] ~repo_lc:(Some Backpack.Prod));
  assert_equal (Ok None)
    (Quest_spec.resolve_lifecycle ~quest_lc:None ~map_lcs:[] ~repo_lc:None);
  (* Conflicting lifecycles across active enclosing maps fail ambiguous *)
  assert_equal (Error (`Ambiguous [ "m1"; "m2" ]))
    (Quest_spec.resolve_lifecycle ~quest_lc:None
       ~map_lcs:[ ("m1", true, Some Backpack.Alpha); ("m2", true, Some Backpack.Prod) ]
       ~repo_lc:(Some Backpack.Beta));
  (* Stage-gated blast_radius: alpha skip, beta surfaces+compat, prod +rollback *)
  let no_br = Result.get_ok (Quest_spec.parse_string sample_valid) in
  assert_equal (Error `Missing_lifecycle)
    (Quest_spec.validate_for_lifecycle ~effective_lifecycle:None no_br);
  assert_equal (Ok ())
    (Quest_spec.validate_for_lifecycle ~effective_lifecycle:(Some Backpack.Alpha) no_br);
  (match Quest_spec.validate_for_lifecycle ~effective_lifecycle:(Some Backpack.Beta) no_br with
   | Error (`Invalid _) -> ()
   | _ -> assert_failure "beta without blast_radius should fail");
  let beta_br_json =
    {|{"version":1,"quest":"q-br","title":"BR","tldr":"t","bump":"minor","lifecycle":"beta","blast_radius":{"surfaces":["cli"],"backwards_compat":"pre-1.0 minor"},"chapters":{"nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} in
  let beta_spec = Result.get_ok (Quest_spec.parse_string beta_br_json) in
  assert_equal (Ok ()) (Quest_spec.validate_for_lifecycle ~effective_lifecycle:(Some Backpack.Beta) beta_spec);
  (match Quest_spec.validate_for_lifecycle ~effective_lifecycle:(Some Backpack.Prod) beta_spec with
   | Error (`Invalid es) -> assert_bool "mentions rollback" (has (String.concat ";" es) "rollback")
   | _ -> assert_failure "prod without rollback should fail");
  let prod_br_json =
    {|{"version":1,"quest":"q-prod","title":"PR","tldr":"t","bump":"major","lifecycle":"prod","blast_radius":{"surfaces":["db"],"backwards_compat":"dual-read","rollback":"revert migration"},"chapters":{"nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} in
  let prod_spec = Result.get_ok (Quest_spec.parse_string prod_br_json) in
  assert_equal (Ok ()) (Quest_spec.validate_for_lifecycle ~effective_lifecycle:(Some Backpack.Prod) prod_spec);
  (* Research diff guard refuses editing lifecycle or blast_radius *)
  let changed_lc = Str.global_replace (Str.regexp_string {|"lifecycle":"beta"|}) {|"lifecycle":"alpha"|} beta_br_json in
  let st _ = Some "todo" in
  assert_equal (Error ["docs/quests/q-br/quest.json"])
    (Quest_spec.json_diff_violations ~quest:"q-br" ~self_node:"n2" ~node_state_of:st
       ~before_json:(Some beta_br_json) ~after_json:(Some changed_lc))

let case_status_chapters_and_rewriter _ =
  let rich = {|{
    "version": 1,
    "quest": "2026-12-02-rich",
    "status": "proposed",
    "date": "2026-12-02",
    "title": "Rich chapters",
    "tldr": "Nested chapters test",
    "bump": "minor",
    "extra_custom": {"keep": 42},
    "chapters": {
      "shape": {"problem": "dup md", "goal": "json", "success_picture": ["1 file"]},
      "scope": {"in": ["quest.json"], "out": ["AGENTS.md"]},
      "contract": {"inputs": ["quest.json"], "outputs": ["verdict"], "error_codes": ["E_INVALID_SPEC"]},
      "design": {
        "data_models": ["QuestSpec"],
        "diagrams": [{"title": "flow", "format": "ascii", "lines": ["a -> b"]}],
        "alternatives_considered": [{"option": "keep md", "why_rejected": "drift"}],
        "failure_modes": [{"scenario": "stale", "mitigation": "fallback"}]
      },
      "decisions": [{"topic": "layout", "before": "flat", "after": "nested", "owner_words": "nested chapters", "date": "2026-12-02"}],
      "red_chair": {
        "findings": [{"id": "rc.1", "rule_id": "llm:eng", "layer": "llm", "severity": "major", "claim": "missing status", "evidence": "quest_spec.ml", "disposition": "settled", "resolution": "added status"}],
        "open_questions": [{"question": "any?", "owner": "owner"}],
        "context_citations": ["storage.json-over-md"]
      },
      "nodes": [{
        "id": "n1", "title": "N1", "intent": "do", "output": "src/a.ml",
        "chapters": {"design": {"summary": "pure", "pseudocode": ["def f(): pass"]}},
        "notes": ["keep small"],
        "acceptance": {"objective": "o", "prove_by": ["make check"], "done_when": "green"}
      }]
    }
  }|} in
  let spec = Result.get_ok (Quest_spec.parse_string rich) in
  assert_equal (Some "proposed") spec.status;
  assert_equal (Some "2026-12-02") spec.date;
  let ch = spec.chapters in
  assert_equal [ "AGENTS.md" ] (Option.get ch.ch_scope).sc_out;
  assert_equal 1 (List.length ch.ch_decisions);
  assert_equal 1 (List.length (Option.get ch.ch_red_chair).rc_findings);
  let n1 = Option.get (Quest_spec.find_node spec "n1") in
  let n1_ds = Option.get (Option.get n1.chapters).nc_design in
  assert_equal (Some "pure") n1_ds.ds_summary;
  assert_equal [ "def f(): pass" ] n1_ds.ds_pseudocode;
  assert_equal [ "keep small" ] n1.notes;
  (* Invalid status & date rejected *)
  assert_invalid "bad status"
    {|{"version":1,"quest":"q-st","status":"wip","title":"t","tldr":"x","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|}
    "invalid status";
  assert_invalid "bad date"
    {|{"version":1,"quest":"q-dt","date":"2026/12/02","title":"t","tldr":"x","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|}
    "invalid date";
  (* resolve_status_json: reads valid status from quest.json strictly *)
  assert_equal None (Quest_spec.resolve_status_json (Some sample_valid));
  assert_equal (Some "active")
    (Quest_spec.resolve_status_json (Some {|{"status":"active"}|}));
  assert_equal None (Quest_spec.resolve_status_json None);
  (* rewrite_quest_status_json preserves chapters & extra_custom *)
  let landed = Result.get_ok (Quest_spec.rewrite_quest_status_json ~new_status:"landed" rich) in
  assert_equal (Some "landed") (Quest_spec.extract_status_from_raw landed);
  assert_bool "extra_custom preserved" (has landed "\"extra_custom\"");
  assert_bool "chapters preserved" (has landed "\"alternatives_considered\"");
  (* json_diff_violations refuses editing status or chapters *)
  let st _ = Some "todo" in
  assert_equal (Error ["docs/quests/2026-12-02-rich/quest.json"])
    (Quest_spec.json_diff_violations ~quest:"2026-12-02-rich" ~self_node:"n2" ~node_state_of:st
       ~before_json:(Some rich) ~after_json:(Some landed));
  let edited_ch = Str.global_replace (Str.regexp_string "AGENTS.md") "README.md" rich in
  assert_equal (Error ["docs/quests/2026-12-02-rich/quest.json"])
    (Quest_spec.json_diff_violations ~quest:"2026-12-02-rich" ~self_node:"n2" ~node_state_of:st
       ~before_json:(Some rich) ~after_json:(Some edited_ch));
  let active_spec = Result.get_ok (Quest_spec.parse_string (Result.get_ok (Quest_spec.rewrite_quest_status_json ~new_status:"active" rich))) in
  assert_equal (Some "active") active_spec.status;
  assert_equal (Some "2026-12-02") active_spec.date

let case_applicative_multi_error_accumulation _ =
  let bad_multi = {|{
    "version": 7,
    "quest": "bad quest",
    "status": "wip",
    "date": "2026/12/02",
    "title": "",
    "tldr": "",
    "bump": "huge",
    "blast_radius": "not-an-object",
    "chapters": {
      "nodes": [
        { "id": "n1", "kind": "bogus", "title": "", "intent": "i", "output": "o",
          "acceptance": { "objective": "", "prove_by": [], "done_when": "" } },
        { "id": "n2", "title": "T", "intent": "", "output": "",
          "acceptance": { "objective": "o", "prove_by": ["ok"], "done_when": "d" } }
      ]
    }
  }|} in
  match Quest_spec.parse_string bad_multi with
  | Ok _ -> assert_failure "expected multi-error Error, got Ok"
  | Error errs ->
      let check sub =
        assert_bool
          (Printf.sprintf "expected %S in [%s]" sub (String.concat "; " errs))
          (List.exists (fun e -> has e sub) errs) in
      check "unsupported spec version: 7";
      check "invalid status";
      check "invalid date";
      check "invalid bump";
      check "blast_radius must be an object or null";
      check "invalid kind";
      check "node n2.intent must be a non-empty string";
      check "node n2.output must be a non-empty string"

let law_rewrite_status_preserves_extra_keys =
  let open QCheck2.Gen in
  let status_gen = oneof_list [ "proposed"; "active"; "landed"; "canceled" ] in
  let extra_gen = pair (int_range 0 999) (oneof_list [ "alpha"; "beta"; "gamma" ]) in
  QCheck2.Test.make ~count:150 ~name:"law_rewrite_status_preserves_extra_keys"
    (triple (option status_gen) status_gen extra_gen)
    (fun (init_st, target_st, (knum, kval)) ->
       let st_field = match init_st with Some s -> Printf.sprintf {|"status":%S,|} s | None -> "" in
       let raw = Printf.sprintf
         {|{"version":1,"quest":"q-law",%s"title":"T","tldr":"x","bump":"patch","custom_num":%d,"custom_tag":%S,"chapters":{"nodes":[{"id":"n1","title":"1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|}
         st_field knum kval in
       match Quest_spec.rewrite_quest_status_json ~new_status:target_st raw with
       | Error _ -> false
       | Ok updated ->
           let j = Yojson.Safe.from_string updated in
           let open Yojson.Safe.Util in
           member "status" j = `String target_st
           && member "custom_num" j = `Int knum
           && member "custom_tag" j = `String kval
           && Result.is_ok (Quest_spec.parse_string updated))

let case_chapters_nodes_depth2_node_chapters_and_strip_chapter_guard _ =
  let unified = {|{
    "version": 1,
    "quest": "2026-12-03-unified",
    "status": "proposed",
    "date": "2026-12-03",
    "title": "Unified Chapters",
    "tldr": "Nodes inside chapters + depth-2 node chapters",
    "bump": "minor",
    "chapters": {
      "shape": {"problem": "asymmetry", "goal": "unified"},
      "nodes": [
        {
          "id": "n1",
          "title": "N1",
          "kind": "code",
          "lane": "standard",
          "depends_on": [],
          "intent": "build",
          "output": "src/a.ml",
          "legacy_markdown": "# old prose preserved",
          "chapters": {
            "contract": {"inputs": ["quest.json"], "outputs": ["ok"], "error_codes": ["E_INVALID_SPEC"]},
            "design": {"summary": "pure decoder", "data_models": ["node_chapters"], "pseudocode": ["def f(): pass"]},
            "decisions": [{"topic": "depth", "before": "flat", "after": "depth2", "owner_words": "ok", "date": "2026-12-03"}]
          },
          "acceptance": {"objective": "o", "prove_by": ["make check"], "done_when": "green"}
        },
        {
          "id": "n2",
          "title": "N2",
          "kind": "code",
          "lane": "micro",
          "depends_on": ["n1"],
          "intent": "follow",
          "output": "src/b.ml",
          "acceptance": {"objective": "o2", "prove_by": ["make check"], "done_when": "green2"}
        }
      ]
    }
  }|} in
  let spec = Result.get_ok (Quest_spec.parse_string unified) in
  assert_equal 2 (List.length (Quest_spec.nodes spec));
  let n1 = Option.get (Quest_spec.find_node spec "n1") in
  let nc = Option.get n1.chapters in
  assert_equal [ "quest.json" ] (Option.get nc.nc_contract).ct_inputs;
  assert_equal (Some "pure decoder") (Option.get nc.nc_design).ds_summary;
  assert_equal [ "def f(): pass" ] (Option.get nc.nc_design).ds_pseudocode;
  assert_equal 1 (List.length nc.nc_decisions);
  let n2 = Option.get (Quest_spec.find_node spec "n2") in
  assert_equal None n2.chapters;
  (* Reject nested node.chapters.nodes *)
  let nested_nodes = {|{"version":1,"quest":"q-nest","title":"t","tldr":"x","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","chapters":{"nodes":[]},"acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} in
  assert_invalid "nested node.chapters.nodes" nested_nodes "nested chapters.nodes inside a node is forbidden";
  (* Reject unknown chapter key in quest.chapters and node.chapters *)
  let bad_qch = {|{"version":1,"quest":"q-bad1","title":"t","tldr":"x","bump":"patch","chapters":{"bogus":{},"nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} in
  assert_invalid "unknown chapters key" bad_qch "unknown key chapters.bogus";
  let bad_nch = {|{"version":1,"quest":"q-bad2","title":"t","tldr":"x","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","chapters":{"scope":{}},"acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} in
  assert_invalid "unknown node.chapters key" bad_nch "unknown key node n1.chapters.scope";
  (* Strict enforce.1 rejections: top-level nodes[], missing chapters, flat node.design, flat node.pseudocode *)
  let top_nodes = {|{"version":1,"quest":"q-top","title":"t","tldr":"x","bump":"patch","nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}|} in
  assert_invalid "top-level nodes rejected" top_nodes
    "nodes must live inside chapters.nodes, not at the top level of quest.json (run scripts/migrate-md-to-json)";
  let both = {|{"version":1,"quest":"q-both","title":"t","tldr":"x","bump":"patch","nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}],"chapters":{"nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} in
  assert_invalid "both nodes and chapters.nodes" both
    "nodes must live inside chapters.nodes, not at the top level of quest.json";
  let flat_design = {|{"version":1,"quest":"q-fd","title":"t","tldr":"x","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","design":"old flat","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} in
  assert_invalid "flat node.design rejected" flat_design
    "node n1: node.design and node.pseudocode moved into node.chapters.design";
  let flat_pseudo = {|{"version":1,"quest":"q-fp","title":"t","tldr":"x","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","pseudocode":["def x(): pass"],"acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} in
  assert_invalid "flat node.pseudocode rejected" flat_pseudo
    "node n1: node.design and node.pseudocode moved into node.chapters.design";
  let missing_ch = {|{"version":1,"quest":"q-noch","title":"t","tldr":"x","bump":"patch"}|} in
  assert_invalid "missing chapters rejected" missing_ch
    "chapters must be an object containing chapters.nodes";
  (* strip_chapter_key Research/Explore diff guard allows editing non-self todo node in chapters.nodes, refuses editing sibling chapters.shape *)
  let st = function "n1" -> Some "landed" | "n2" -> Some "todo" | _ -> None in
  let ok_edit = Str.global_replace (Str.regexp_string {|"intent": "follow"|}) {|"intent": "refined"|} unified in
  assert_equal (Ok ())
    (Quest_spec.json_diff_violations ~quest:"2026-12-03-unified" ~self_node:"n1" ~node_state_of:st
       ~before_json:(Some unified) ~after_json:(Some ok_edit));
  let bad_shape = Str.global_replace (Str.regexp_string {|"asymmetry"|}) {|"tampered"|} unified in
  assert_equal (Error [ "docs/quests/2026-12-03-unified/quest.json" ])
    (Quest_spec.json_diff_violations ~quest:"2026-12-03-unified" ~self_node:"n1" ~node_state_of:st
       ~before_json:(Some unified) ~after_json:(Some bad_shape))

let case_preflight_research_red_ink_dims_and_node_tldr _ =
  let full_json = {|{
    "version": 1,
    "quest": "2026-12-06-pf",
    "status": "proposed",
    "title": "Preflight & Dims",
    "tldr": "Tests preflight_research, 10-dim fields, and node tldr.",
    "bump": "minor",
    "chapters": {
      "shape": {
        "problem": "p",
        "goal": "g",
        "demo": ["$ bp3 q check demo", "-> ok"],
        "success_picture": ["clean"],
        "preflight_research": {
          "mode": "full",
          "summary": "Audited core and SOTA.",
          "files_read": ["src/quest/chapter.ml"],
          "sota_refs": [{"source": "https://example.com/sota", "takeaway": "Use CLI gates."}],
          "constraints_challenged": ["Drop mutable cache."]
        }
      },
      "design": {
        "summary": "Dense OCaml",
        "layout": ["  src/quest/chapter.ml"],
        "names": ["preflight_research"],
        "concepts": ["de-complecting"]
      },
      "nodes": [
        {
          "id": "node-parser-1-schema",
          "node": "parser.1",
          "title": "parser-schema",
          "tldr": "Add preflight_research and node tldr decoding to Quest_spec.",
          "intent": "build",
          "output": "src/quest/quest_spec.ml",
          "acceptance": {"objective": "o", "prove_by": ["make check"], "done_when": "green"}
        }
      ]
    }
  }|} in
  let spec = Result.get_ok (Quest_spec.parse_string full_json) in
  let sh = Option.get spec.chapters.ch_shape in
  assert_equal [ "$ bp3 q check demo"; "-> ok" ] sh.sh_demo;
  (match sh.sh_preflight_research with
   | Some (Quest_spec.Preflight_full pf) ->
       assert_equal "Audited core and SOTA." pf.pf_summary;
       assert_equal [ "src/quest/chapter.ml" ] pf.pf_files_read;
       assert_equal 1 (List.length pf.pf_sota_refs);
       assert_equal [ "Drop mutable cache." ] pf.pf_constraints_challenged
   | _ -> assert_failure "expected Preflight_full");
  let ds = Option.get spec.chapters.ch_design in
  assert_equal [ "  src/quest/chapter.ml" ] ds.ds_layout;
  assert_equal [ "preflight_research" ] ds.ds_names;
  assert_equal [ "de-complecting" ] ds.ds_concepts;
  let n = Option.get (Quest_spec.find_node spec "node-parser-1-schema") in
  assert_equal (Some "Add preflight_research and node tldr decoding to Quest_spec.") n.tldr;
  (* Waived mode parses cleanly *)
  let waived_json = {|{
    "version": 1, "quest": "q-w", "title": "W", "tldr": "t", "bump": "patch",
    "chapters": {
      "shape": {"preflight_research": {"mode": "waived", "reason": "inherited", "from_map": "m1"}},
      "nodes": [{"id": "node-fix-1", "title": "F", "intent": "i", "output": "o", "acceptance": {"objective": "o", "prove_by": ["p"], "done_when": "d"}}]
    }
  }|} in
  let wspec = Result.get_ok (Quest_spec.parse_string waived_json) in
  (match (Option.get wspec.chapters.ch_shape).sh_preflight_research with
   | Some (Quest_spec.Preflight_waived { pf_reason = "inherited"; pf_from_map = Some "m1" }) -> ()
   | _ -> assert_failure "expected Preflight_waived with from_map");
  (* Invalid mode, empty files_read, unknown field, non-string tldr rejected *)
  assert_invalid "bad preflight mode"
    {|{"version":1,"quest":"q","title":"T","tldr":"t","bump":"patch","chapters":{"shape":{"preflight_research":{"mode":"skip"}},"nodes":[{"id":"n1","title":"T","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|}
    "mode invalid: skip";
  assert_invalid "empty files_read"
    {|{"version":1,"quest":"q","title":"T","tldr":"t","bump":"patch","chapters":{"shape":{"preflight_research":{"mode":"full","summary":"s","files_read":[],"sota_refs":[{"source":"https://a","takeaway":"t"}]}},"nodes":[{"id":"n1","title":"T","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|}
    "files_read";
  assert_invalid "non-string node tldr"
    {|{"version":1,"quest":"q","title":"T","tldr":"t","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"T","tldr":123,"intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|}
    ".tldr must be a string"

let case_dep_ref_and_cross_repo_quest_deps _ =
  assert_equal (Ok (Dep_ref.Local "foo-bar")) (Dep_ref.parse "foo-bar");
  assert_equal
    (Ok (Dep_ref.Cross_repo { repo = "margin"; slug = "2026-12-11-margin-canvas" }))
    (Dep_ref.parse "margin:2026-12-11-margin-canvas");
  assert_equal "margin:2026-12-11-margin-canvas"
    (Dep_ref.to_string (Dep_ref.Cross_repo { repo = "margin"; slug = "2026-12-11-margin-canvas" }));
  assert_bool "is_cross_repo true" (Dep_ref.is_cross_repo (Dep_ref.Cross_repo { repo = "m"; slug = "q" }));
  assert_bool "is_cross_repo false" (not (Dep_ref.is_cross_repo (Dep_ref.Local "q")));
  List.iter (fun bad ->
    assert_bool ("should reject " ^ bad) (not (Dep_ref.is_valid bad)))
    [ ""; ":foo"; "margin:"; "a:b:c"; "Margin:foo"; "margin:foo_bar"; "margin:foo bar" ];
  let ok_json = {|{
    "version": 1, "quest": "q-xrepo", "title": "X", "tldr": "t", "bump": "patch",
    "depends_on": ["local-q", "margin:2026-12-11-margin-canvas"],
    "chapters": {"nodes": [{"id": "n1", "title": "N1", "intent": "i", "output": "o", "acceptance": {"objective": "o", "prove_by": ["p"], "done_when": "d"}}]}
  }|} in
  let spec = Result.get_ok (Quest_spec.parse_string ok_json) in
  assert_equal [ "local-q"; "margin:2026-12-11-margin-canvas" ] spec.depends_on;
  assert_invalid "malformed cross-repo dep"
    {|{"version":1,"quest":"q-bad","title":"X","tldr":"t","bump":"patch","depends_on":["a:b:c"],"chapters":{"nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|}
    "invalid cross-repo dependency ref";
  assert_invalid "empty repo side"
    {|{"version":1,"quest":"q-bad2","title":"X","tldr":"t","bump":"patch","depends_on":[":slug"],"chapters":{"nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|}
    "invalid cross-repo dependency ref"

let case_closes_tickets_validation_and_diff_guard _ =
  let base = Result.get_ok (Quest_spec.parse_string sample_valid) in
  assert_equal [] base.closes_tickets;
  let with_tickets = {|{
    "version": 1, "quest": "q-ct", "title": "CT", "tldr": "t", "bump": "minor",
    "closes_tickets": [70, 69],
    "chapters": {"nodes": [{"id": "n1", "title": "N1", "intent": "i", "output": "o", "acceptance": {"objective": "o", "prove_by": ["p"], "done_when": "d"}}]}
  }|} in
  let spec = Result.get_ok (Quest_spec.parse_string with_tickets) in
  assert_equal [ 70; 69 ] spec.closes_tickets;
  (* Status rewrite preserves closes_tickets *)
  let landed = Result.get_ok (Quest_spec.rewrite_quest_status_json ~new_status:"landed" with_tickets) in
  assert_equal [ 70; 69 ] (Result.get_ok (Quest_spec.parse_string landed)).closes_tickets;
  (* Research/explore diff guard refuses editing closes_tickets *)
  let edited = Str.global_replace (Str.regexp_string "[70, 69]") "[70, 69, 71]" with_tickets in
  let st _ = Some "todo" in
  assert_equal (Error [ "docs/quests/q-ct/quest.json" ])
    (Quest_spec.json_diff_violations ~quest:"q-ct" ~self_node:"n2" ~node_state_of:st
       ~before_json:(Some with_tickets) ~after_json:(Some edited));
  (* Invalid closes_tickets rejected *)
  let mk bad = Printf.sprintf
    {|{"version":1,"quest":"q-bad","title":"X","tldr":"t","bump":"patch","closes_tickets":%s,"chapters":{"nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|}
    bad in
  assert_invalid "zero ticket" (mk "[0]") "positive integer";
  assert_invalid "negative ticket" (mk "[-3]") "positive integer";
  assert_invalid "string ticket" (mk {|["69"]|}) "positive integer";
  assert_invalid "duplicate ticket" (mk "[69, 70, 69]") "duplicate";
  assert_invalid "non-array closes_tickets" (mk "69") "must be an array"

let case_auto_land_validation_and_diff_guard _ =
  let base = Result.get_ok (Quest_spec.parse_string sample_valid) in
  assert_equal false base.auto_land;
  let with_al = {|{
    "version": 1, "quest": "q-al", "title": "AL", "tldr": "t", "bump": "minor",
    "auto_land": true,
    "chapters": {"nodes": [{"id": "n1", "title": "N1", "intent": "i", "output": "o", "acceptance": {"objective": "o", "prove_by": ["p"], "done_when": "d"}}]}
  }|} in
  let spec = Result.get_ok (Quest_spec.parse_string with_al) in
  assert_equal true spec.auto_land;
  let landed = Result.get_ok (Quest_spec.rewrite_quest_status_json ~new_status:"landed" with_al) in
  assert_equal true (Result.get_ok (Quest_spec.parse_string landed)).auto_land;
  let flipped = Str.global_replace (Str.regexp_string "true") "false" with_al in
  let st _ = Some "todo" in
  assert_equal (Error [ "docs/quests/q-al/quest.json" ])
    (Quest_spec.json_diff_violations ~quest:"q-al" ~self_node:"n2" ~node_state_of:st
       ~before_json:(Some with_al) ~after_json:(Some flipped));
  assert_invalid "non-bool auto_land"
    {|{"version":1,"quest":"q-bad","title":"X","tldr":"t","bump":"patch","auto_land":"yes","chapters":{"nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|}
    "auto_land must be a boolean"

let case_sha256 _ =
  (* Fixed hashlib vectors, including the one- and two-block padding boundary. *)
  [ "", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
    "abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
    "abc\n", "edeaaff3f1774ad2888673770c6d64097e391bc362d7d6fb34982ddf0efd18cb";
    String.make 55 'a', "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318";
    String.make 56 'a', "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a";
    String.make 64 'a', "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb";
    String.make 1000 'a', "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3";
    String.init 256 Char.chr, "40aff2e9d2d8922e47afd4648e6967497158785fbd1da870e7110266bf944880" ]
  |> List.iter (fun (bytes, digest) ->
         assert_equal ~printer:Fun.id digest (Blueprint.sha256 bytes))

let replace_once from into s =
  let re = Str.regexp_string from in
  let _ = Str.search_forward re s 0 in
  Str.replace_first re into s

let scan = {|
  {"id":"scan","direction":"at_most","limit":100,"max_spread":0,"repeats":2,
   "workload":{"operation":"read","phase":"mixed",
    "fixture":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "environment":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    "load":{"volume":5,"concurrency":2,"mix":[
      {"operation":"read","weight":80},{"operation":"write","weight":20}]}},
   "metric":{"name":"logical_scans","comparison":"absolute"},
   "contributors":[{"quest":"2026-11-27-demo","node":"node-r-1-research"}]}|}

let snapshot version =
  Printf.sprintf {|{"version":%d,"components":[
    {"id":"queue","facets":["query"],"checks":[%s]},
    {"id":"cache","facets":[],"checks":[%s]}]}|} version scan
    (replace_once "absolute" "amplification" scan)

let decoded = function Ok x -> x | Error es -> assert_failure (String.concat "; " es)

let case_snapshot _ =
  let open Blueprint in
  let raw = snapshot 1 in
  let s = decoded (decode_snapshot raw) in
  assert_equal 1 s.version;
  assert_equal [("cache","scan","x"); ("queue","scan","count")]
    (List.map (fun c -> let check = List.hd c.checks in
       c.component_id, check.check_id, compared_unit check.metric) s.components);
  let change value = replace_once "\"limit\":100" ("\"limit\":" ^ value) raw in
  let largest = decoded (decode_snapshot (change "9007199254740991")) in
  assert_equal 9007199254740991. (List.hd (List.nth largest.components 1).checks).limit;
  let reject s = assert_bool s (Result.is_error (decode_snapshot s)) in
  reject (change "9007199254740992");
  reject (change "100.0");
  reject (change "-1");
  reject {|{"version":2,"components":[{"id":"queue"}]}|};
  List.iter (fun (a,b) -> reject (replace_once a b raw))
    [ "queue","cache"; "queue","queue-"; "scan"," scan";
      scan, scan ^ "," ^ scan; "\"query\"", "\"query\",\"query\"";
      "\"limit\":100", "\"limit\":1,\"limit\":100";
      "\"volume\":5", "\"volume\":3"; "concurrency\":2","concurrency\":1";
      "weight\":80","weight\":70"; "write","read"; "read","absent";
      "aaaaaaaa","Aaaaaaaa"; "bbbbbbbb","b"; "logical_scans","other";
      "\"name\"", "\"unit\":\"ms\",\"name\""; "absolute","relative";
      "repeats\":2","repeats\":10001"; "max_spread\":0","max_spread\":0.5";
      "mixed","hot"; "at_most","less";
      "node-r-1-research","r.1";
      {|{"quest":"2026-11-27-demo","node":"node-r-1-research"}|}, "" ];
  reject (replace_once "logical_scans" "cpu" (change "1e999"))

let pin_json version digest =
  Printf.sprintf {|{"path":"blueprints/blueprint.v%d.json","sha256":"%s"}|} version digest

let with_design ~quest ~local =
  sample_valid
  |> replace_once {|"nodes": [|} ({|"design":|} ^ quest ^ {|,"nodes": [|})
  |> replace_once {|"node": "r.1"|} ({|"chapters":{"design":|} ^ local ^ {|},"node": "r.1"|})

let scan_refs = {|"checks":[{"component":"queue","check":"scan"}]|}

let case_design_pin _ =
  let pin = pin_json 1 (String.make 64 'a') in
  let quest = {|{"blueprint":{"pin":|} ^ pin ^ {|},"correctness_radius":"low"}|} in
  let local = {|{"blueprint":{|} ^ scan_refs ^ {|},"perf_radius":"high"}|} in
  let raw = with_design ~quest ~local in
  let spec = decoded (Quest_spec.parse_string raw) in
  let d = Option.get spec.chapters.ch_design in
  assert_equal (Some Blueprint.Low) d.ds_correctness_radius;
  assert_equal None d.ds_perf_radius;
  let n = List.hd spec.chapters.ch_nodes in
  let nd = Option.get (Option.get n.chapters).nc_design in
  assert_equal (Some Blueprint.High) nd.ds_perf_radius;
  assert_equal [("queue","scan")] (Option.get nd.ds_blueprint).check_refs;
  assert_invalid "local pin" (with_design ~quest ~local:quest) "pin";
  assert_invalid "missing pin" (with_design ~quest:"{}" ~local) "pin";
  assert_invalid "quest pin" (with_design ~quest:local ~local:"{}") "pin";
  List.iter (fun (a,b,msg) -> assert_invalid a (replace_once a b raw) msg)
    [ "blueprints/","../blueprints/","path"; "blueprints/","/blueprints/","path";
      "v1.json","latest.json","path"; "v1.json","v01.json","path";
      "v1.json","v0.json","path"; "aaaa","Aaaa","sha256";
      {|"low"|},"null","correctness_radius"; "high","severe","perf_radius";
      pin,"null","pin"; scan_refs,{|"checks":null|},"checks";
      scan_refs,scan_refs ^ "," ^ scan_refs,"duplicate";
      {|"check":"scan"|},{|"check":"scan","limit":1|},"unknown key";
      {|"chapters": {|},{|"chapters": {}, "chapters": {|},"duplicate";
      {|"chapters":{"design":|},{|"chapters":{"design":{},"design":|},"duplicate";
      {|"blueprint":|},{|"blueprint":null,"blueprint":|},"duplicate" ]

let owner = "2026-11-27-demo"
let revision = String.make 40 '1'
let first_id = "node-r-1-research"
let second_id = "node-ex-1-probe"

let blob version bytes : Blueprint.blob =
  { revision; mode = "100644"; bytes;
    repo_path = Printf.sprintf "docs/quests/%s/blueprints/blueprint.v%d.json" owner version }

let pinned_book version bytes =
  let pin = pin_json version (Blueprint.sha256 bytes) in
  let quest = Printf.sprintf
    {|{"blueprint":{"pin":%s,"components":["cache"]},"correctness_radius":"low","perf_radius":"medium"}|} pin in
  let local = {|{"blueprint":{|} ^ scan_refs ^ {|},"perf_radius":"high"}|} in
  with_design ~quest ~local
  |> replace_once {|"node": "ex.1"|} ({|"chapters":{"design":|} ^ local ^ {|},"node": "ex.1"|})

let resolve_book raw selected =
  let spec = decoded (Quest_spec.parse_string raw) in
  Quest_spec.resolve_blueprint ~quest:owner ~revision ~blob:selected spec

let expect_error label = function
  | Error es -> assert_bool (String.concat "; " es) (List.exists (fun e -> has e label) es)
  | Ok _ -> assert_failure ("expected " ^ label)

let case_resolve_blueprint _ =
  let open Blueprint in
  let bytes = snapshot 2 in
  let book = pinned_book 2 bytes and b = blob 2 bytes in
  let binding = decoded (resolve_book book (Some b)) in
  let r = match binding with Pinned r -> r | Unpinned -> assert_failure "lost pin" in
  let one = List.hd (decoded (obligations r)) in
  assert_equal 1 (List.length (decoded (obligations r)));
  assert_equal (owner,"queue","scan") one.key;
  assert_equal (List.sort compare [first_id;second_id]) one.referrers;
  assert_equal [owner,first_id] one.definition.contributors;
  assert_equal [first_id] (List.hd (decoded (obligations ~node:first_id r))).referrers;
  assert_equal [] (decoded (obligations ~node:"node-g-1-gate" r));
  expect_error "unknown_ref" (obligations ~node:"r.1" r);
  let first = List.find (fun n -> n.node_id = first_id) r.scopes in
  assert_equal ["cache";"queue"] first.components_used;
  assert_equal (Some Low,Some High) (first.correctness_radius,first.perf_radius);
  let inherited = replace_once {|"components":["cache"]|} scan_refs book in
  let all = match decoded (resolve_book inherited (Some b)) with
    | Pinned x -> decoded (obligations x) | _ -> assert_failure "lost inherited" in
  assert_equal 4 (List.length (List.hd all).referrers);
  expect_error "missing_blob" (resolve_book book None);
  List.iter (fun wrong -> expect_error "wrong_source" (resolve_book book (Some wrong)))
    [{b with revision=String.make 40 '2'}; {b with mode="120000"};
     {b with repo_path=replace_once owner "other" b.repo_path}];
  expect_error "wrong_source" (resolve_book (replace_once owner "other" book) (Some b));
  expect_error "invalid_snapshot" (resolve_book (pinned_book 1 bytes) (Some (blob 1 bytes)));
  expect_error "digest_mismatch" (resolve_book book (Some {b with bytes=bytes ^ "\n"}));
  expect_error "correctness_radius" (resolve_book
    (replace_once {|"correctness_radius":"low",|} "" book) (Some b));
  expect_error "queue/absent" (resolve_book (replace_once "scan" "absent" book) (Some b));
  let dangling = replace_once first_id "absent" bytes in
  expect_error "absent" (resolve_book (pinned_book 2 dangling) (Some (blob 2 dangling)))

let case_review _ =
  let open Blueprint in
  let side v bytes edit =
    decoded (resolve_book (edit (pinned_book v bytes)) (Some (blob v bytes))) in
  let v1 = snapshot 1 and v2 = snapshot 2 in
  let base = side 1 v1 Fun.id and next = side 2 v2 Fun.id in
  let legacy = decoded (resolve_book sample_valid None) in
  let compare approved proposed = decoded (compare_review ~approved ~proposed) in
  let unchanged = {review_required=false; changed_scopes=[]} in
  assert_equal unchanged (compare legacy legacy);
  assert_equal unchanged (compare base base);
  let added = compare legacy base in
  assert_bool "addition" added.review_required;
  assert_bool "includes unreferenced checks" (List.mem (Check ("cache","scan")) added.changed_scopes);
  assert_equal added (compare base legacy);
  expect_error "missing_blob" (resolve_book (pinned_book 1 v1) None);
  assert_equal {review_required=true; changed_scopes=[]} (compare base next);
  expect_error "version" (compare_review ~approved:next ~proposed:base);
  let raise_limit = replace_once "\"limit\":100" "\"limit\":10000" in
  expect_error "digest_mismatch"
    (resolve_book (pinned_book 1 v1) (Some (blob 1 (raise_limit v1))));
  expect_error "version" (compare_review ~approved:base ~proposed:(side 1 (raise_limit v1) Fun.id));
  let changed scopes proposed =
    assert_equal {review_required=true; changed_scopes=scopes} (compare base proposed) in
  List.iter (fun edit -> changed [Check ("queue","scan")] (side 2 (edit v2) Fun.id))
    [raise_limit; replace_once "mixed" "warm"; replace_once "at_most" "at_least";
     replace_once first_id second_id; replace_once "absolute" "amplification";
     replace_once "\"repeats\":2" "\"repeats\":3"];
  changed [Component "queue"] (side 2 (replace_once "query" "reader" v2) Fun.id);
  changed [Node first_id] (side 1 v1 (replace_once "high" "critical"));
  changed [Node first_id] (side 1 v1 (replace_once scan_refs {|"checks":[]|}));
  let no_cache_check = replace_once (replace_once "absolute" "amplification" scan) "" v2 in
  changed [Check ("cache","scan")] (side 2 no_cache_check Fun.id)

let case_structured_prove_by_decode_and_render _ =
  let raw =
    {|{"version":1,"quest":"2026-12-29-pb","title":"PB","tldr":"t","bump":"minor","chapters":{"nodes":[
      {"id":"n-both","title":"Both","intent":"i","output":"src/a.ml",
       "acceptance":{"objective":"both","prove_by":{"cmds":["dune test"," make check "],"checks":["verify edge"]},"done_when":"d"}},
      {"id":"n-gate-only","title":"GateOnly","intent":"i","output":"src/b.ml",
       "acceptance":{"objective":"gate only","prove_by":{"checks":["verify behavior"]},"done_when":"d2"}},
      {"id":"n-cmds-only","title":"CmdsOnly","intent":"i","output":"src/c.ml",
       "acceptance":{"objective":"cmds only","prove_by":{"cmds":["dune exec test/unit/test_quest_spec.exe"]},"done_when":"d3"}},
      {"id":"n-legacy","title":"Legacy","intent":"i","output":"src/d.ml",
       "acceptance":{"objective":"legacy","prove_by":[" make check-full "],"done_when":"d4"}}
    ]}}|} in
  (match Quest_spec.parse_string raw with
   | Error es -> assert_failure ("structured prove_by failed: " ^ String.concat "; " es)
   | Ok spec ->
       let both = Option.get (Quest_spec.find_node spec "n-both") in
       assert_equal [ "dune test"; " make check " ] both.acceptance.prove_by.pb_cmds;
       assert_equal [ "verify edge" ] both.acceptance.prove_by.pb_checks;
       assert_equal false both.acceptance.prove_by.pb_legacy;
       let acc_both = Quest_spec.render_acceptance both in
       assert_bool "both cmds rendered" (has acc_both "- **prove by (cmds):** dune test;  make check ");
       assert_bool "both checks rendered" (has acc_both "- **prove by (checks):** verify edge");
       let gate_only = Option.get (Quest_spec.find_node spec "n-gate-only") in
       assert_equal [] gate_only.acceptance.prove_by.pb_cmds;
       assert_equal [ "verify behavior" ] gate_only.acceptance.prove_by.pb_checks;
       assert_equal false gate_only.acceptance.prove_by.pb_legacy;
       let acc_go = Quest_spec.render_acceptance gate_only in
       assert_bool "gate-only omits cmds line" (not (has acc_go "**prove by (cmds):**"));
       assert_bool "gate-only renders checks line" (has acc_go "- **prove by (checks):** verify behavior");
       let cmds_only = Option.get (Quest_spec.find_node spec "n-cmds-only") in
       assert_equal [ "dune exec test/unit/test_quest_spec.exe" ] cmds_only.acceptance.prove_by.pb_cmds;
       assert_equal [] cmds_only.acceptance.prove_by.pb_checks;
       assert_bool "cmds-only omits checks line" (not (has (Quest_spec.render_acceptance cmds_only) "**prove by (checks):**"));
       let legacy = Option.get (Quest_spec.find_node spec "n-legacy") in
       assert_equal [ " make check-full " ] legacy.acceptance.prove_by.pb_cmds;
       assert_equal [] legacy.acceptance.prove_by.pb_checks;
       assert_equal true legacy.acceptance.prove_by.pb_legacy;
       let cl_both = Code_lookup.acceptance both in
       assert_equal (`Assoc [ "cmds", `List [ `String "dune test"; `String " make check " ];
                              "checks", `List [ `String "verify edge" ] ])
         (Yojson.Safe.Util.member "prove_by" cl_both);
       let cl_legacy = Code_lookup.acceptance legacy in
       assert_equal (`List [ `String " make check-full " ])
         (Yojson.Safe.Util.member "prove_by" cl_legacy));
  let wrap pb =
    Printf.sprintf
      {|{"version":1,"quest":"q-bad","title":"T","tldr":"t","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":%s,"done_when":"d"}}]}}|}
      pb in
  assert_invalid "empty obj" (wrap {|{}|}) "at least one entry in cmds or checks";
  assert_invalid "both empty" (wrap {|{"cmds":[],"checks":[]}|}) "at least one entry in cmds or checks";
  assert_invalid "unknown key" (wrap {|{"cmds":["ok"],"bogus":["x"]}|}) "unknown key";
  assert_invalid "blank cmd" (wrap {|{"cmds":["   "]}|}) "non-empty string";
  assert_invalid "non-string check" (wrap {|{"checks":[123]}|}) "non-empty string";
  assert_invalid "bad type" (wrap {|"make check"|}) "object {cmds, checks} or legacy array"

let case_is_tail_code_node _ =
  let mk_spec nodes_json =
    Result.get_ok
      (Quest_spec.parse_string
         (Printf.sprintf
            {|{"version":1,"quest":"2026-12-29-tail","title":"Tail","tldr":"t","bump":"minor","chapters":{"nodes":[%s]}}|}
            (String.concat "," nodes_json))) in
  let mk_node ?(kind = "code") ?(node = "") id deps =
    let node_field = if node = "" then "" else Printf.sprintf {|"node":%S,|} node in
    let deps_json = String.concat "," (List.map (Printf.sprintf "%S") deps) in
    Printf.sprintf
      {|{"id":%S,%s"title":%S,"kind":%S,"depends_on":[%s],"intent":"i","output":"o","acceptance":{"objective":"o","prove_by":{"checks":["ok"]},"done_when":"d"}}|}
      id node_field id kind deps_json in
  (* 1. Linear: code A -> code B *)
  let lin = mk_spec [ mk_node ~node:"a.1" "node-a-1" []; mk_node ~node:"b.1" "node-b-1" [ "node-a-1" ] ] in
  assert_equal false (Quest_spec.is_tail_code_node lin "node-a-1");
  assert_equal false (Quest_spec.is_tail_code_node lin "a.1");
  assert_equal true (Quest_spec.is_tail_code_node lin "node-b-1");
  assert_equal true (Quest_spec.is_tail_code_node lin "b.1");
  assert_equal false (Quest_spec.is_tail_code_node lin "missing");
  (* 2. Branching diamond + parallel tails *)
  let diamond =
    mk_spec [
      mk_node "n-a" [];
      mk_node "n-b" [ "n-a" ];
      mk_node "n-c" [ "n-a" ];
      mk_node "n-d" [ "n-b"; "n-c" ];
    ] in
  assert_equal false (Quest_spec.is_tail_code_node diamond "n-a");
  assert_equal false (Quest_spec.is_tail_code_node diamond "n-b");
  assert_equal false (Quest_spec.is_tail_code_node diamond "n-c");
  assert_equal true (Quest_spec.is_tail_code_node diamond "n-d");
  let parallel =
    mk_spec [
      mk_node "n-a" [];
      mk_node "n-b" [ "n-a" ];
      mk_node "n-c" [ "n-a" ];
    ] in
  assert_equal false (Quest_spec.is_tail_code_node parallel "n-a");
  assert_equal true (Quest_spec.is_tail_code_node parallel "n-b");
  assert_equal true (Quest_spec.is_tail_code_node parallel "n-c");
  (* 3. Code followed only by non-code nodes remains a tail code node *)
  let trailing_non_code =
    mk_spec [
      mk_node ~node:"c.1" "node-c-1" [];
      mk_node ~node:"c.2" "node-c-2" [ "node-c-1" ];
      mk_node ~kind:"human-actor" "node-ha-1" [ "node-c-2" ];
      mk_node ~kind:"direct" "node-d-1" [ "node-c-2" ];
      mk_node ~kind:"research" "node-r-1" [ "node-ha-1" ];
    ] in
  assert_equal false (Quest_spec.is_tail_code_node trailing_non_code "c.1");
  assert_equal true (Quest_spec.is_tail_code_node trailing_non_code "c.2");
  assert_equal false (Quest_spec.is_tail_code_node trailing_non_code "node-ha-1");
  assert_equal false (Quest_spec.is_tail_code_node trailing_non_code "node-d-1");
  assert_equal false (Quest_spec.is_tail_code_node trailing_non_code "node-r-1");
  (* 4. Transitive code dependent across a non-code bridge makes upstream code intermediate *)
  let bridged =
    mk_spec [
      mk_node "node-a" [];
      mk_node ~kind:"human-gate" "node-gate" [ "node-a" ];
      mk_node "node-b" [ "node-gate" ];
    ] in
  assert_equal false (Quest_spec.is_tail_code_node bridged "node-a");
  assert_equal false (Quest_spec.is_tail_code_node bridged "node-gate");
  assert_equal true (Quest_spec.is_tail_code_node bridged "node-b")

let law_every_code_dag_has_tail_code_node =
  let open QCheck2.Gen in
  let kind_gen = oneof_list [ Store.Code; Store.Code; Store.Human_actor; Store.Human_gate; Store.Research; Store.Direct ] in
  let mk_node id kind deps =
    { Quest_spec.id; node = id; title = id; tldr = None; kind; lane = "standard";
      lane_explicit = true; depends_on = deps; intent = "i"; output = "o";
      acceptance = { objective = "o"; prove_by = { pb_cmds = []; pb_checks = ["ok"]; pb_legacy = false }; done_when = "d"; trace = [] };
      target = None; max_iterations = None; notes = []; chapters = None } in
  let spec_gen =
    int_range 1 8 >>= fun n ->
    let ids = List.init n (fun i -> Printf.sprintf "n%d" i) in
    let node_gens = List.mapi (fun i id ->
      let earlier = List.filteri (fun j _ -> j < i) ids in
      let* kind = kind_gen in
      let* ds =
        list_size (int_range 0 (List.length earlier)) (oneof_list (if earlier = [] then [""] else earlier))
        >|= fun xs -> List.filter (fun d -> d <> "") xs |> List.sort_uniq String.compare in
      return (mk_node id kind ds)) ids in
    flatten_list node_gens >|= fun ch_nodes ->
    { Quest_spec.version = 1; quest = "q-law"; status = Some "proposed"; date = None;
      title = "L"; tldr = "t"; goal_type = "default"; bump = "patch"; home_repo = "";
      lifecycle = None; blast_radius = None; depends_on = []; closes_tickets = [];
      auto_land = false; prerequisites = [];
      chapters = { ch_nodes; ch_shape = None; ch_scope = None; ch_contract = None;
                   ch_design = None; ch_decisions = []; ch_red_chair = None } } in
  QCheck2.Test.make ~count:200 ~name:"law_every_code_dag_has_tail_code_node" spec_gen
    (fun spec ->
       let ns = Quest_spec.nodes spec in
       let code_ns = List.filter (fun (n : Quest_spec.node_spec) -> n.kind = Store.Code) ns in
       let non_code_false =
         List.for_all (fun (n : Quest_spec.node_spec) ->
           n.kind = Store.Code || not (Quest_spec.is_tail_code_node spec n.id)) ns in
       let direct_dep_not_tail =
         List.for_all (fun (n : Quest_spec.node_spec) ->
           if n.kind <> Store.Code then true
           else List.for_all (fun d -> not (Quest_spec.is_tail_code_node spec d)) n.depends_on) ns in
       let some_tail_if_any_code =
         code_ns = [] || List.exists (fun (n : Quest_spec.node_spec) -> Quest_spec.is_tail_code_node spec n.id) code_ns in
       non_code_false && direct_dep_not_tail && some_tail_if_any_code)

let () =
  run_test_tt_main
    ("quest_spec" >::: [
       "case_is_tail_code_node" >:: case_is_tail_code_node;
       "case_structured_prove_by_decode_and_render" >:: case_structured_prove_by_decode_and_render;
       "case_review" >:: case_review;
       "case_resolve_blueprint" >:: case_resolve_blueprint;
       "case_design_pin" >:: case_design_pin;
       "case_snapshot" >:: case_snapshot;
       "case_sha256" >:: case_sha256;
       "case_dep_ref_and_cross_repo_quest_deps" >:: case_dep_ref_and_cross_repo_quest_deps;
       "case_closes_tickets_validation_and_diff_guard" >:: case_closes_tickets_validation_and_diff_guard;
       "case_auto_land_validation_and_diff_guard" >:: case_auto_land_validation_and_diff_guard;
       "case_parse_valid_spec_and_render_acceptance" >:: case_parse_valid_spec_and_render_acceptance;
       "case_parse_rejects_malformed_and_invalid_specs" >:: case_parse_rejects_malformed_and_invalid_specs;
       "case_topo_sort_handles_exp_prefixed_ids" >:: case_topo_sort_handles_exp_prefixed_ids;
       "case_json_diff_violations_allows_only_non_self_todo_node_edits" >:: case_json_diff_violations_allows_only_non_self_todo_node_edits;
       "case_lifecycle_resolution_and_blast_radius_gate" >:: case_lifecycle_resolution_and_blast_radius_gate;
       "case_status_chapters_and_rewriter" >:: case_status_chapters_and_rewriter;
       "case_applicative_multi_error_accumulation" >:: case_applicative_multi_error_accumulation;
       "case_chapters_nodes_depth2_node_chapters_and_strip_chapter_guard" >:: case_chapters_nodes_depth2_node_chapters_and_strip_chapter_guard;
       "case_preflight_research_red_ink_dims_and_node_tldr" >:: case_preflight_research_red_ink_dims_and_node_tldr;
       QCheck_ounit.to_ounit2_test law_topo_sort_places_every_dep_before_dependent;
       QCheck_ounit.to_ounit2_test law_rewrite_status_preserves_extra_keys;
       QCheck_ounit.to_ounit2_test law_every_code_dag_has_tail_code_node;
     ])
