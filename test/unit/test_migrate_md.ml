(* Unit + QCheck2 tests for src/quest/migrate_md.ml:
   frontmatter parsing, NODE.md extraction, hybrid quest.json non-destructive
   merge, LOG/FEEDBACK/ICEBOX/icebox/*.md conversion, root governance ->
   context.json, and double-run byte-identity. *)
open OUnit2

let sample_quest_md =
  "---\nstatus: landed\ndate: 2026-11-23\nbump: minor\nhome_repo: bp3\n---\n\n\
   # Sample Quest Title\n\n\
   **TL;DR**\n\
   Cleanly migrate legacy markdown into JSON.\n\n\
   ## Context\n\
   Some historical prose with `backticks` and [links](README.md).\n"

let sample_node_md =
  "---\ndate: 2026-11-23\nnode: core.1\nkind: code\nlane: standard\ndepends_on: []\n---\n\n\
   # core.1 - build core\n\n\
   ## TL;DR\n\
   Implement core module.\n\n\
   ## Output\n\
   src/core.ml\n\n\
   ## Acceptance gates\n\
   - make check passes\n\
   - dune test passes\n\n\
   ```text\n$ make check\n```\n"

let case_parse_frontmatter _ =
  let (fm, body) = Migrate_md.parse_frontmatter sample_quest_md in
  assert_equal (Some "landed") (Migrate_md.fm_get fm "status");
  assert_equal (Some "2026-11-23") (Migrate_md.fm_get fm "date");
  assert_equal (Some "minor") (Migrate_md.fm_get fm "bump");
  assert_equal (Some "bp3") (Migrate_md.fm_get fm "home_repo");
  assert_bool "body has heading" (Util.contains_sub body "# Sample Quest Title")

let case_quest_of_md_valid_and_lossless _ =
  let j = Migrate_md.quest_of_md
    ~quest:"2026-11-23-sample"
    ~quest_md:sample_quest_md
    ~node_mds:[("node-core-1-build-core", sample_node_md)]
    ~stub_node_ids:[] in
  (match Quest_spec.parse_json j with
   | Ok spec ->
       assert_equal "2026-11-23-sample" spec.quest;
       assert_equal (Some "landed") spec.status;
       assert_equal (Some "2026-11-23") spec.date;
       assert_equal "minor" spec.bump;
       let ns = Quest_spec.nodes spec in
       assert_equal 1 (List.length ns);
       let n = List.hd ns in
       assert_equal "node-core-1-build-core" n.id;
       assert_equal "core.1" n.node;
       assert_equal 2 (List.length n.acceptance.prove_by.pb_cmds);
       assert_equal true n.acceptance.prove_by.pb_legacy
   | Error es -> assert_failure ("Quest_spec failed: " ^ String.concat "; " es));
  (* Verbatim legacy_markdown preserved *)
  let open Yojson.Safe.Util in
  assert_equal sample_quest_md (j |> member "chapters" |> member "shape" |> member "legacy_markdown" |> to_string);
  let n0 = j |> member "chapters" |> member "nodes" |> index 0 in
  assert_equal sample_node_md (n0 |> member "legacy_markdown" |> to_string)

let case_quest_of_md_zero_nodes_synthesizes_archive _ =
  let j = Migrate_md.quest_of_md
    ~quest:"2026-11-05-bp3-mvp"
    ~quest_md:"---\nstatus: landed\n---\n\n# MVP\n\nEarly prose.\n"
    ~node_mds:[]
    ~stub_node_ids:[] in
  match Quest_spec.parse_json j with
  | Ok spec ->
      assert_equal 1 (List.length (Quest_spec.nodes spec));
      assert_equal (Some "2026-11-05") spec.date
  | Error es -> assert_failure ("Quest_spec failed on 0-node quest: " ^ String.concat "; " es)

let case_quest_of_md_missing_status_defaults_landed _ =
  let j = Migrate_md.quest_of_md
    ~quest:"2026-11-15-toy-fleet-a"
    ~quest_md:"# Toy fleet-a\n\nScope: toy.\n"
    ~node_mds:[("node-1-hello", "# hello\n")]
    ~stub_node_ids:[] in
  match Quest_spec.parse_json j with
  | Ok spec ->
      assert_equal (Some "landed") spec.status
  | Error es -> assert_failure ("Quest_spec failed on statusless quest: " ^ String.concat "; " es)

let case_hybrid_merge_non_destructive _ =
  let existing = Yojson.Safe.from_string {|{
    "version": 1,
    "quest": "2026-11-30-hybrid",
    "title": "Hand-Authored JSON Title",
    "tldr": "Hand-authored TLDR must survive untouched.",
    "bump": "patch",
    "chapters": {
      "shape": {
        "problem": "Hand-authored problem",
        "goal": "Hand-authored goal"
      }
    },
    "nodes": [
      {
        "id": "node-core-1-build-core",
        "node": "core.1",
        "title": "Hand-Authored Node Title",
        "kind": "code",
        "lane": "standard",
        "depends_on": [],
        "intent": "Keep this intent.",
        "output": "src/keep.ml",
        "acceptance": {
          "objective": "Keep objective",
          "prove_by": ["make check"],
          "done_when": "Green"
        }
      }
    ]
  }|} in
  let merged = Migrate_md.merge_hybrid_quest
    ~existing ~quest_md:(Some sample_quest_md)
    ~node_mds:[("node-core-1-build-core", sample_node_md)] in
  (match Quest_spec.parse_json merged with
   | Ok spec ->
       assert_equal "Hand-Authored JSON Title" spec.title;
       assert_equal "Hand-authored TLDR must survive untouched." spec.tldr;
       assert_equal "patch" spec.bump;
       assert_equal (Some "landed") spec.status;
       assert_equal (Some "2026-11-23") spec.date
   | Error es -> assert_failure ("Hybrid merge invalid: " ^ String.concat "; " es));
  let open Yojson.Safe.Util in
  assert_equal "Hand-authored problem"
    (merged |> member "chapters" |> member "shape" |> member "problem" |> to_string);
  assert_equal sample_quest_md
    (merged |> member "chapters" |> member "shape" |> member "legacy_markdown" |> to_string);
  assert_equal sample_node_md
    (merged |> member "chapters" |> member "nodes" |> index 0 |> member "legacy_markdown" |> to_string);
  (* Idempotency: merging a second time is byte-identical *)
  let merged2 = Migrate_md.merge_hybrid_quest
    ~existing:merged ~quest_md:(Some sample_quest_md)
    ~node_mds:[("node-core-1-build-core", sample_node_md)] in
  assert_equal (Migrate_md.pretty_json merged) (Migrate_md.pretty_json merged2)

let case_log_feedback_icebox _ =
  let log_md = "# Log\n\n## 2026-11-23\nFirst entry.\n\n## 2026-11-24\nSecond entry.\n" in
  let lj = Migrate_md.log_of_md ~quest:"2026-11-23-q" ~raw_md:log_md ~existing:None in
  let open Yojson.Safe.Util in
  assert_equal 2 (lj |> member "entries" |> to_list |> List.length);
  assert_equal log_md (lj |> member "legacy_markdown" |> to_string);
  let fb_md = "---\ndate: 2026-11-25\n---\n\n# Feedback\nGreat quest.\n" in
  let fj = Migrate_md.feedback_of_md ~quest:"2026-11-23-q" ~raw_md:fb_md ~existing:None in
  assert_equal "2026-11-25" (fj |> member "date" |> to_string);
  assert_equal fb_md (fj |> member "legacy_markdown" |> to_string);
  let ib_md = "---\nstatus: frozen\ndate: 2026-11-11\npromoted: null\n---\n\n# Reviewer Fix\nBody.\n" in
  let ij = Migrate_md.icebox_entry_of_md ~slug:"2026-11-11-reviewer-fix" ~raw_md:ib_md ~existing:None in
  assert_equal "Reviewer Fix" (ij |> member "title" |> to_string);
  assert_equal `Null (ij |> member "promoted");
  assert_equal ib_md (ij |> member "legacy_markdown" |> to_string)

let case_root_governance_to_context _ =
  let constraints_md = "# Constraints\n\nOCaml 5.5.2 and Bash only.\n\n| 2026-11-25 | owner | keep it minimal | ocaml |\n" in
  let grading_md = "# Grading gate\n\nRun dune:\n\n```sh\ndune test\n```\n\n1. Always pass dune test.\n2. Never touch real data.\n" in
  let context_md = "# Context\n\nResearch notes.\n" in
  match Migrate_md.context_of_legacy_root
    ~repo:"predictor" ~default_gate:"make check-full" ~today:"2026-12-02"
    ~constraints_md:(Some constraints_md)
    ~grading_md:(Some grading_md)
    ~context_md:(Some context_md)
    ~concepts_json:None with
  | Error es -> assert_failure ("context_of_legacy_root failed: " ^ String.concat "; " es)
  | Ok j ->
      (match Context_spec.parse_json ~expected_repo:"predictor" j with
       | Error es -> assert_failure ("Context_spec.parse_json failed: " ^ String.concat "; " es)
       | Ok doc ->
           assert_equal "predictor" doc.repo;
           assert_bool "has grading" (doc.grading <> None);
           assert_bool "has claims" (doc.claims <> None));
      let open Yojson.Safe.Util in
      assert_equal constraints_md (j |> member "chapters" |> member "rules" |> member "legacy_markdown" |> to_string);
      assert_equal grading_md (j |> member "chapters" |> member "grading" |> member "legacy_markdown" |> to_string);
      assert_equal context_md (j |> member "chapters" |> member "claims" |> member "legacy_markdown" |> to_string)

let law_hybrid_merge_idempotent =
  QCheck2.Test.make ~count:50 ~name:"law_hybrid_merge_idempotent"
    QCheck2.Gen.(pair (string_size (int_range 1 80)) (string_size (int_range 1 80)))
    (fun (q_prose, n_prose) ->
      let q_md = "---\nstatus: landed\n---\n\n# Title\n\n" ^ q_prose ^ "\n" in
      let n_md = "---\nnode: a.1\n---\n\n# Node\n\n" ^ n_prose ^ "\n" in
      let first = Migrate_md.quest_of_md ~quest:"2026-12-02-law"
        ~quest_md:q_md ~node_mds:[("node-a-1", n_md)] ~stub_node_ids:[] in
      let second = Migrate_md.merge_hybrid_quest
        ~existing:first ~quest_md:(Some q_md) ~node_mds:[("node-a-1", n_md)] in
      Migrate_md.pretty_json first = Migrate_md.pretty_json second
      && match Quest_spec.parse_json first with Ok _ -> true | Error _ -> false)

let case_rewrite_map_icebox_paths _ =
  let raw = {|{
    "version": 1,
    "id": "demo-map",
    "status": "active",
    "quests": [
      {"slug": "q1", "icebox": ["docs/icebox/2026-11-24-a.md", "docs/icebox/2026-11-24-missing.md"]},
      {"slug": "q2", "icebox": ["docs/icebox/2026-11-24-already.json"]}
    ]
  }|} in
  let j = Yojson.Safe.from_string raw in
  let icebox_exists p = p = "docs/icebox/2026-11-24-a.json" in
  let (j', n) = Migrate_md.rewrite_map_icebox_paths ~icebox_exists j in
  assert_equal ~printer:string_of_int 1 n;
  let open Yojson.Safe.Util in
  let qs = j' |> member "quests" |> to_list in
  let q1_ib = List.nth qs 0 |> member "icebox" |> to_list |> List.map to_string in
  assert_equal [ "docs/icebox/2026-11-24-a.json"; "docs/icebox/2026-11-24-missing.md" ] q1_ib;
  let (j'', n2) = Migrate_md.rewrite_map_icebox_paths ~icebox_exists j' in
  assert_equal ~printer:string_of_int 0 n2;
  assert_equal (Migrate_md.pretty_json j') (Migrate_md.pretty_json j'')

let case_upgrade_quest_chapters_moves_nodes_and_folds_design _ =
  let raw = {|{
    "version": 1,
    "quest": "2026-12-01-old",
    "status": "proposed",
    "title": "Old",
    "tldr": "Top-level nodes",
    "bump": "minor",
    "chapters": {"shape": {"problem": "p"}},
    "nodes": [
      {
        "id": "n1",
        "title": "N1",
        "intent": "i",
        "output": "src/a.ml",
        "design": "flat summary",
        "pseudocode": ["def f(): pass"],
        "legacy_markdown": "# keep me",
        "acceptance": {"objective": "o", "prove_by": ["make check"], "done_when": "ok"}
      }
    ]
  }|} in
  let j = Yojson.Safe.from_string raw in
  let (j1, changed1) = Migrate_md.upgrade_quest_chapters j in
  assert_bool "first pass changed" changed1;
  let open Yojson.Safe.Util in
  assert_equal `Null (member "nodes" j1);
  let ns = j1 |> member "chapters" |> member "nodes" |> to_list in
  assert_equal 1 (List.length ns);
  let n0 = List.hd ns in
  assert_equal `Null (member "design" n0);
  assert_equal `Null (member "pseudocode" n0);
  assert_equal "# keep me" (n0 |> member "legacy_markdown" |> to_string);
  assert_equal "flat summary" (n0 |> member "chapters" |> member "design" |> member "summary" |> to_string);
  assert_equal [ "def f(): pass" ] (n0 |> member "chapters" |> member "design" |> member "pseudocode" |> to_list |> List.map to_string);
  assert_bool "upgraded spec parses" (Result.is_ok (Quest_spec.parse_json j1));
  let (j2, changed2) = Migrate_md.upgrade_quest_chapters j1 in
  assert_bool "second pass is no-op" (not changed2);
  assert_equal (Migrate_md.pretty_json j1) (Migrate_md.pretty_json j2)

let law_upgrade_quest_chapters_idempotent =
  QCheck2.Test.make ~count:50 ~name:"law_upgrade_quest_chapters_idempotent"
    QCheck2.Gen.(pair (option (string_size ~gen:printable (int_range 1 30))) (list_size (int_range 0 3) (string_size ~gen:printable (int_range 1 20))))
    (fun (design_opt, pseudo) ->
      let design_f = match design_opt with Some s when String.trim s <> "" -> [("design", `String s)] | _ -> [] in
      let pseudo_f = if pseudo <> [] then [("pseudocode", `List (List.map (fun s -> `String s) pseudo))] else [] in
      let node = `Assoc ([
        ("id", `String "n1"); ("title", `String "N1"); ("intent", `String "i"); ("output", `String "src/a.ml");
        ("acceptance", `Assoc [("objective", `String "o"); ("prove_by", `List [`String "p"]); ("done_when", `String "d")]);
      ] @ design_f @ pseudo_f) in
      let doc = `Assoc [
        ("version", `Int 1); ("quest", `String "q-law"); ("title", `String "T");
        ("tldr", `String "x"); ("bump", `String "patch"); ("nodes", `List [node]);
      ] in
      let (j1, c1) = Migrate_md.upgrade_quest_chapters doc in
      let (j2, c2) = Migrate_md.upgrade_quest_chapters j1 in
      c1 && (not c2) && Migrate_md.pretty_json j1 = Migrate_md.pretty_json j2
      && Result.is_ok (Quest_spec.parse_json j1))

let () =
  run_test_tt_main
    ("migrate_md" >::: [
       "case_parse_frontmatter" >:: case_parse_frontmatter;
       "case_quest_of_md_valid_and_lossless" >:: case_quest_of_md_valid_and_lossless;
       "case_quest_of_md_zero_nodes_synthesizes_archive" >:: case_quest_of_md_zero_nodes_synthesizes_archive;
       "case_quest_of_md_missing_status_defaults_landed" >:: case_quest_of_md_missing_status_defaults_landed;
       "case_hybrid_merge_non_destructive" >:: case_hybrid_merge_non_destructive;
       "case_log_feedback_icebox" >:: case_log_feedback_icebox;
       "case_root_governance_to_context" >:: case_root_governance_to_context;
       "case_rewrite_map_icebox_paths" >:: case_rewrite_map_icebox_paths;
       "case_upgrade_quest_chapters_moves_nodes_and_folds_design" >:: case_upgrade_quest_chapters_moves_nodes_and_folds_design;
       QCheck_ounit.to_ounit2_test law_hybrid_merge_idempotent;
       QCheck_ounit.to_ounit2_test law_upgrade_quest_chapters_idempotent;
     ])
