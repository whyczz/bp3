(* Render edges (test-pyramid unit.4): short commits, change counts,
   waves, the ASCII and Mermaid diagrams, and the quest and node tables,
   against golden files derived independently of the code
   (golden/README.md). The tables print to stdout, so [capture] reads
   it back through a pipe; no file, git or process. *)
open OUnit2

let capture f =
  flush stdout;
  let (r, w) = Unix.pipe () in
  let saved = Unix.dup Unix.stdout in
  Unix.dup2 w Unix.stdout; Unix.close w;
  Fun.protect ~finally:(fun () -> flush stdout; Unix.dup2 saved Unix.stdout; Unix.close saved) f;
  let b = Buffer.create 256 and chunk = Bytes.create 4096 in
  let rec go () = let n = Unix.read r chunk 0 4096 in if n > 0 then (Buffer.add_subbytes b chunk 0 n; go ()) in
  go (); Unix.close r; Buffer.contents b

let assoc s = match Yojson.Safe.from_string s with `Assoc fs -> fs | _ -> assert false

let read path = let ic = open_in_bin path in let s = really_input_string ic (in_channel_length ic) in close_in ic; s

let four_node : (string * Yojson.Safe.t) list =
  match Yojson.Safe.from_string {|{
    "quest": "q1", "rollup": "active",
    "nodes": [
      {"node": "node-a", "state": "landed", "cycle": 1, "fin": "node_fin", "deps": []},
      {"node": "node-b", "state": "blocked", "cycle": 2, "deps": ["node-a"]},
      {"node": "node-c", "state": "todo", "cycle": 1, "deps": ["node-b"]},
      {"node": "node-d", "state": "todo", "cycle": 1, "deps": ["node-a"]}],
    "ready_set_waves": [["node-d"]],
    "starved": [{"blocked": "node-b", "starved": ["node-c"]}]}|} with
  | `Assoc fs -> fs | _ -> assert false

let case_short_commit_keeps_seven_characters_and_dashes_a_missing_commit _ =
  List.iter (fun (c, want) -> assert_equal ~printer:Fun.id want (Render.short_commit c))
    [ (Some "e9c2ce3cb4ef0134be55a97156b2024712f9a13b", "e9c2ce3"); (Some "abc", "abc"); (None, "-") ]

let case_change_counts_tallies_added_updated_and_removed_paths _ =
  let j = Yojson.Safe.from_string {|[{"change":"+"},{"change":"u"},{"change":"u"},{"change":"-"},{"x":1}]|} in
  assert_equal ~printer:Fun.id "+1 u2 -1" (Render.change_counts j);
  assert_equal ~printer:Fun.id "?" (Render.change_counts `Null)

let case_diagram_waves_reads_each_wave_as_a_list_of_ids _ =
  assert_equal [ [ "node-d" ] ] (Render.diagram_waves four_node);
  assert_equal [] (Render.diagram_waves [])

let case_emit_ascii_draws_the_fixed_four_node_rollup _ =
  assert_equal ~printer:Fun.id (read "golden/four-node.txt") (Render.emit_ascii four_node "2026-11-19T00:00:00Z")

let case_emit_mermaid_draws_the_fixed_four_node_rollup _ =
  assert_equal ~printer:Fun.id (read "golden/four-node.mmd") (Render.emit_mermaid four_node "2026-11-19T00:00:00Z")

let eight_node = assoc {|{
    "quest": "q2", "rollup": "active",
    "nodes": [
      {"node": "node-a", "state": "landed", "cycle": 1, "fin": "node_fin", "deps": []},
      {"node": "node-b", "state": "blocked", "cycle": 2, "deps": ["node-a"]},
      {"node": "node-c", "state": "todo", "cycle": 1, "deps": ["node-b"]},
      {"node": "node-d", "state": "todo", "cycle": 1, "deps": ["node-a"]},
      {"node": "node-e", "state": "todo", "cycle": 1, "deps": ["node-a", "node-d"]},
      {"node": "node-f", "state": "todo", "cycle": 1, "deps": ["node-b"]},
      {"node": "node-g", "state": "todo", "deps": []},
      {"node": "node-h", "state": "todo", "cycle": 1, "deps": ["node-g"]}],
    "ready_set_waves": [["node-d", "node-g"], ["node-e", "node-h"]],
    "starved": [{"blocked": "node-b", "starved": ["node-c", "node-f"]}]}|}

let case_emit_ascii_keeps_wave_dep_and_starved_order_in_a_richer_rollup _ =
  assert_equal ~printer:Fun.id (read "golden/eight-node.txt") (Render.emit_ascii eight_node "2026-11-19T00:00:00Z")

let case_emit_mermaid_keeps_wave_dep_and_starved_order_in_a_richer_rollup _ =
  assert_equal ~printer:Fun.id (read "golden/eight-node.mmd") (Render.emit_mermaid eight_node "2026-11-19T00:00:00Z")

let case_diagram_waves_reads_a_non_list_wave_as_one_id _ =
  assert_equal [ [ "x" ]; [ "a"; "b" ] ] (Render.diagram_waves (assoc {|{"ready_set_waves": ["x", ["a", "b"]]}|}))

let case_render_table_quest_prints_the_header_and_padded_node_rows _ =
  let fields = assoc {|{"quest": "q1", "state": "active", "rollup": "active", "ready": ["node-d", "node-e"],
    "nodes": [
      {"node": "node-a", "state": "landed", "cycle": 1, "commit": "e9c2ce3cb4ef0134be55a97156b2024712f9a13b",
       "changes": [{"change": "+"}, {"change": "u"}]},
      {"node": "node-b", "state": "blocked", "cycle": 2}]}|} in
  assert_equal ~printer:Fun.id (read "golden/table-quest.txt") (capture (fun () -> Render.render_table_quest fields))

let case_render_table_node_prints_the_summary_line_and_change_rows _ =
  let fields = assoc {|{"quest": "q1", "node": "node-a", "state": "approved", "cycle": 2,
    "commit": "e9c2ce3cb4ef0134be55a97156b2024712f9a13b", "legal_edges": ["land", "block", "delete"],
    "changes": [{"change": "+", "path": "src/a.ml"}, {"change": "u", "path": "test/b.sh"}]}|} in
  assert_equal ~printer:Fun.id (read "golden/table-node.txt") (capture (fun () -> Render.render_table_node fields))

let case_render_table_node_marks_missing_fields_none_dash_and_unknown _ =
  assert_equal ~printer:Fun.id "q1 / n — todo, cycle 0, commit -, legal: none\n? changes unknown\n"
    (capture (fun () -> Render.render_table_node (assoc {|{"quest": "q1", "node": "n", "state": "todo"}|})))

let case_emit_ascii_writes_none_for_every_empty_section _ =
  let s = Render.emit_ascii [ ("quest", `String "q0"); ("rollup", `String "proposed") ] "T" in
  assert_equal ~printer:Fun.id
    "quest q0 diagram (generated from live state at T)\nrollup: proposed\nnodes:\n  (none)\ndeps:\n  (none)\nwaves:\n  (none)\nstarved:\n  (none)\n" s

let case_merge_warnings_preserves_structured_objects_under_version_ahead _ =
  let w_obj = Backpack.warning_no_repo_config () in
  let base = `Assoc [ ("ok", `Bool true); ("warnings", `List [ w_obj ]) ] in
  let merged = Render.merge_warnings ~version_ahead_active:true base in
  let ws = Yojson.Safe.Util.(merged |> member "warnings" |> to_list) in
  assert_equal ~printer:string_of_int 2 (List.length ws);
  assert_equal w_obj (List.nth ws 0);
  assert_equal (`String "W_VERSION_AHEAD") (List.nth ws 1);
  (* Dedups when W_VERSION_AHEAD is already present as string or object *)
  let dup_str = Render.merge_warnings ~version_ahead_active:true merged in
  assert_equal 2 (List.length Yojson.Safe.Util.(dup_str |> member "warnings" |> to_list));
  let obj_va = `Assoc [ ("ok", `Bool true); ("warnings", `List [ `Assoc [ ("code", `String "W_VERSION_AHEAD") ] ]) ] in
  let dup_obj = Render.merge_warnings ~version_ahead_active:true obj_va in
  assert_equal 1 (List.length Yojson.Safe.Util.(dup_obj |> member "warnings" |> to_list));
  (* No warnings keeps field absent *)
  let clean = Render.merge_warnings ~version_ahead_active:false (`Assoc [ ("ok", `Bool true) ]) in
  assert_equal `Null (Yojson.Safe.Util.member "warnings" clean)

let case_first_ts_of_text_extracts_first_ledger_timestamp _ =
  assert_equal (Some "2026-11-30T23:51:04Z")
    (Render.first_ts_of_text "\n  {\"ts\":\"2026-11-30T23:51:04Z\",\"edge\":\"create\"}\n{\"ts\":\"2026-12-01T00:00:00Z\"}\n");
  assert_equal None (Render.first_ts_of_text "");
  assert_equal None (Render.first_ts_of_text "{\"edge\":\"create\"}\n");
  assert_equal None (Render.first_ts_of_text "not-json\n")

let case_node_json_include_changes_false_skips_git_diff_and_emits_null _ =
  let s = { (Store.fresh_state ()) with Store.st = "handed_off"; last_commit = Some "deadbeefdeadbeef" } in
  let j = Render.node_json ~include_changes:false "q1" "node-a" s [] (Store.timing_of_text "") in
  assert_equal `Null (Yojson.Safe.Util.member "changes" j);
  assert_equal (`String "deadbeefdeadbeef") (Yojson.Safe.Util.member "commit" j)

let case_node_verdict_emits_history_while_node_json_stays_slim _ =
  let s = { (Store.fresh_state ()) with Store.st = "landed"; cycle = 2; last_commit = Some "bbbb222" } in
  let h : Store.node_history = {
    revisions = [
      { rev_cycle = 1; rev_commit = "aaaa111"; rev_ts = "2026-12-03T01:00:00Z"; rev_reason = "c1"; rev_outcome = None; rev_skip_verify = None };
      { rev_cycle = 2; rev_commit = "bbbb222"; rev_ts = "2026-12-03T01:10:00Z"; rev_reason = "c2"; rev_outcome = None; rev_skip_verify = None };
    ];
    grades = [
      { gr_cycle = 1; gr_commit = Some "aaaa111"; gr_verdict = "needs_fix"; gr_mechanical = true;
        gr_rule_ids = [ "craft.railway" ]; gr_ts = "2026-12-03T01:05:00Z"; gr_reason = "fix"; gr_run_id = Some "r1"; gr_skip_verify = None };
      { gr_cycle = 2; gr_commit = Some "bbbb222"; gr_verdict = "ship"; gr_mechanical = false;
        gr_rule_ids = []; gr_ts = "2026-12-03T01:12:00Z"; gr_reason = "ok"; gr_run_id = None; gr_skip_verify = None };
    ];
  } in
  let slim = Render.node_json ~include_changes:false "q1" "node-a" s [] (Store.timing_of_text "") in
  assert_equal `Null (Yojson.Safe.Util.member "revisions" slim);
  assert_equal `Null (Yojson.Safe.Util.member "grades" slim);
  let full = Render.node_verdict ~include_changes:false ~history:h "q1" "node-a" s [] (Store.timing_of_text "") in
  let open Yojson.Safe.Util in
  assert_equal 2 (List.length (full |> member "revisions" |> to_list));
  assert_equal 2 (List.length (full |> member "grades" |> to_list));
  let g0 = List.hd (full |> member "grades" |> to_list) in
  assert_equal 1 (g0 |> member "cycle" |> to_int);
  assert_equal true (g0 |> member "mechanical" |> to_bool);
  assert_equal [ "craft.railway" ] (g0 |> member "rule_ids" |> to_list |> List.map to_string)

let case_node_tldr_surfaces_in_json_table_and_tree_while_preserving_golden _ =
  let s = { (Store.fresh_state ()) with Store.st = "todo"; cycle = 1 } in
  let j = Render.node_json ~include_changes:false ~tldr:"Implement pure decoder and tests." "q1" "parser.1" s [] (Store.timing_of_text "") in
  assert_equal (`String "Implement pure decoder and tests.") (Yojson.Safe.Util.member "tldr" j);
  let fields = assoc {|{"quest": "q1", "state": "active", "rollup": "active", "ready": ["parser.1"],
    "nodes": [
      {"node": "parser.1", "state": "todo", "cycle": 1, "tldr": "Implement pure decoder and tests."},
      {"node": "cli.1", "state": "todo", "cycle": 1}]}|} in
  let tbl = capture (fun () -> Render.render_table_quest fields) in
  assert_bool "table includes tldr header" (Claude_tx.contains tbl "tldr");
  assert_bool "table includes node tldr" (Claude_tx.contains tbl "Implement pure decoder and tests.");
  let tree = capture (fun () -> Render.render_tree fields) in
  assert_bool "tree includes tldr line" (Claude_tx.contains tree "tldr: Implement pure decoder and tests.");
  let single = assoc {|{"quest": "q1", "node": "parser.1", "state": "todo", "cycle": 1, "tldr": "Implement pure decoder and tests.", "legal_edges": ["handoff"]}|} in
  let ntbl = capture (fun () -> Render.render_table_node single) in
  assert_bool "node table includes tldr" (Claude_tx.contains ntbl "tldr: Implement pure decoder and tests.");
  let ntree = capture (fun () -> Render.render_tree_node single) in
  assert_bool "node tree includes tldr" (Claude_tx.contains ntree "tldr: Implement pure decoder and tests.")

let case_render_table_quests_formats_aligned_quest_rows _ =
  let payload = Yojson.Safe.from_string {|{
    "ok": true,
    "quests": [
      {"quest": "q-alpha", "state": "proposed", "rollup": "active",
       "nodes": [{"state": "landed"}, {"state": "todo"}], "ready": ["n2"]},
      {"quest": "q-beta", "state": "proposed", "rollup": "landed",
       "nodes": [{"state": "landed"}], "ready": []}
    ]}|} in
  let out = capture (fun () -> Render.print_verdict ~fmt:"table" ~skip_version_check:true payload) in
  let expected =
    "quest    state     rollup  nodes  ready\n\
     q-alpha  proposed  active  1/2    n2\n\
     q-beta   proposed  landed  1/1    -\n"
  in
  assert_equal ~printer:Fun.id expected out;
  let empty = capture (fun () ->
    Render.print_verdict ~fmt:"table" ~skip_version_check:true
      (Yojson.Safe.from_string {|{"ok": true, "quests": []}|})) in
  assert_equal ~printer:Fun.id "quest  state  rollup  nodes  ready\n" empty

let revision rev_cycle rev_commit rev_ts rev_reason : Store.revision_entry =
  { rev_cycle; rev_commit; rev_ts; rev_reason; rev_outcome = None; rev_skip_verify = None }

let select_handoff _ =
  let open Node_reading in
  let a = revision 1 "a" "03" "original"
  and b = revision 2 "b" "02" "fix"
  and c = revision 3 "a" "01" "restored" in
  let history = [a; b; c] in
  assert_equal (Error No_handoff) (select [] (Some "a"));
  assert_equal (Error Commit_mismatch) (select history (Some "d"));
  assert_equal (Ok b) (select [a; b] None);
  assert_equal (Ok b) (select history (Some "b"));
  assert_equal (Ok c) (select history None);
  assert_equal (Ok c) (select history (Some "a"))

let patch_evidence _ =
  let open Node_reading in
  let a = "diff --git a/a b/a\ndeleted file mode 100644\n--- a/a\n+++ /dev/null\n"
  and b = "diff --git a/b b/b\n--- a/b\n+++ b/b\n" in
  let removed = "@@ -1,2 +0,0 @@ guard\n--- header  \n-old\n"
  and added = "@@ -0,0 +1,2 @@\n+++ header\n+new  " in
  let patch = a ^ removed ^ b ^ added in
  let packet = excerpts ~status:"D\000a\000M\000b\000" patch in
  assert_equal (Some 4) packet.changed_lines;
  assert_equal ["a"; "b"] (List.map (fun h -> h.path) packet.key_hunks);
  List.iter2 (fun expected h ->
      assert_equal expected (String.sub patch h.offset h.length))
    [removed; added] packet.key_hunks;
  assert_equal [Some "guard"; None] (List.map (fun h -> h.heading) packet.key_hunks);
  let check status patch count =
    let p = excerpts ~status patch in
    assert_equal count p.changed_lines;
    assert_equal [] p.key_hunks in
  check "" "" (Some 0);
  check "R100\000a\000b\000" "diff --git a/a b/b\nsimilarity index 100%\nrename from a\nrename to b\n" (Some 0);
  check "M\000b\000" (b ^ "GIT binary patch\n") None;
  check "M\000b\000" (b ^ "@@ -1 +1 @@\n+x\n") None;
  check "" patch None;
  let large = "@@ -1 +1,2 @@\n-x\n+y\n+z\n" in
  let mixed = excerpts ~status:"D\000a\000M\000b\000" (a ^ removed ^ b ^ large) in
  assert_equal ["b"; "a"] (List.map (fun h -> h.path) mixed.key_hunks)

let type_change _ =
  let deleted = "@@ -1 +0,0 @@\n-old\n" in
  let added = "@@ -0,0 +1 @@\n+target\n" in
  let replacement = "@@ -1 +1 @@\n-before\n+after\n" in
  let patch = "diff --git a/a b/a\ndeleted file mode 100644\n" ^ deleted ^
              "diff --git a/a b/a\nnew file mode 120000\n" ^ added ^
              "diff --git a/b b/b\n" ^ replacement in
  let open Node_reading in
  let p = excerpts ~status:"T\000a\000M\000b\000" patch in
  assert_equal (Some 4) p.changed_lines;
  assert_equal ["b"; "a"] (List.map (fun h -> h.path) p.key_hunks);
  assert_equal [replacement; deleted]
    (List.map (fun h -> String.sub patch h.offset h.length) p.key_hunks)

let packet_bytes _ =
  let open Yojson.Safe.Util in
  let packet status patch =
    let result = Render.reading_packet ~repo:"repo" ~quest:"q" ~node:"node-n"
        ~revision:(revision 2 "abc" "" "intent\027") ~parent:None ~status ~patch in
    let json = Yojson.Safe.to_string result in
    assert_bool "escaped" (not (String.contains json '\027'));
    let parsed = Yojson.Safe.from_string json in
    let fields = keys parsed in
    assert_equal "full_diff" (List.hd (List.rev fields));
    assert_equal ["ok"; "repo"; "key_hunks"] (List.take 3 fields);
    parsed in
  let patch = "diff --git a/x b/x\n@@ -0,0 +1 @@\n+é\027\t  \n" in
  let p = packet "A\000\255\001\000" patch in
  assert_equal patch (member "full_diff" p |> to_string);
  let h = member "key_hunks" p |> index 0 in
  assert_equal "ff01" (h |> member "path" |> member "hex" |> to_string);
  assert_equal "@@ -0,0 +1 @@\n+é\027\t  \n" (h |> member "excerpt" |> to_string);
  assert_equal (`String "low") (member "signal" p);
  assert_equal (`Int 1) (member "rough_minutes" p);
  let binary = packet "M\000x\000" "diff --git a/x b/x\nGIT binary patch\n\255" in
  assert_equal (`String "unknown") (member "signal" binary);
  assert_equal [`Null; `Null] (List.map (fun k -> member k binary) ["changed_lines"; "rough_minutes"]);
  let invalid = packet "A\000x\000" "diff --git a/x b/x\n@@ -0,0 +1 @@\n+\255\n" in
  let decode value =
    assert_equal (`String "hex") (member "encoding" value);
    let digits = member "hex" value |> to_string in
    String.init (String.length digits / 2) (fun i ->
        Char.chr (int_of_string ("0x" ^ String.sub digits (2*i) 2))) in
  let excerpt = invalid |> member "key_hunks" |> index 0 in
  let full = decode (member "full_diff" invalid) in
  let slice = String.sub full (member "offset" excerpt |> to_int) (member "length" excerpt |> to_int) in
  assert_equal "@@ -0,0 +1 @@\n+\255\n" slice;
  assert_equal slice (decode (member "excerpt" excerpt));
  let hex = binary |> member "full_diff" |> member "hex" |> to_string in
  assert_equal "64696666202d2d67697420612f7820622f780a4749542062696e6172792070617463680aff" hex
let case_node_json_surfaces_approval_decider_distinctly _ =
  let open Yojson.Safe.Util in
  let unapproved = { (Store.fresh_state ()) with Store.node_kind = Store.Human_actor; st = "todo" } in
  let j0 = Render.node_json ~include_changes:false "q1" "a1" unapproved [] (Store.timing_of_text "") in
  assert_equal `Null (member "approval" j0);
  let approved_lgtm = {
    (Store.fresh_state ()) with
    Store.node_kind = Store.Human_actor; st = "landed";
    approved_decider = Some "human-lgtm-from-llm-session";
    approved_reason = "owner LGTM in chat";
  } in
  let j1 = Render.node_json ~include_changes:false "q1" "a1" approved_lgtm [] (Store.timing_of_text "") in
  let ap1 = member "approval" j1 in
  assert_equal ~printer:Fun.id "human-lgtm-from-llm-session" (ap1 |> member "decider" |> to_string);
  assert_equal ~printer:Fun.id "owner LGTM in chat" (ap1 |> member "reason" |> to_string);
  let approved_human = {
    (Store.fresh_state ()) with
    Store.node_kind = Store.Human_gate; st = "landed";
    approved_decider = Some "human";
    approved_reason = "direct terminal sign-off";
  } in
  let j2 = Render.node_json ~include_changes:false "q1" "g1" approved_human [] (Store.timing_of_text "") in
  assert_equal ~printer:Fun.id "human" (j2 |> member "approval" |> member "decider" |> to_string)

let () =
  run_test_tt_main
    ("render" >::: [
       "packet_bytes" >:: packet_bytes;
       "type_change" >:: type_change;
       "patch_evidence" >:: patch_evidence;
       "select_handoff" >:: select_handoff;
       "case_short_commit_keeps_seven_characters_and_dashes_a_missing_commit" >:: case_short_commit_keeps_seven_characters_and_dashes_a_missing_commit;
       "case_change_counts_tallies_added_updated_and_removed_paths" >:: case_change_counts_tallies_added_updated_and_removed_paths;
       "case_diagram_waves_reads_each_wave_as_a_list_of_ids" >:: case_diagram_waves_reads_each_wave_as_a_list_of_ids;
       "case_emit_ascii_draws_the_fixed_four_node_rollup" >:: case_emit_ascii_draws_the_fixed_four_node_rollup;
       "case_emit_mermaid_draws_the_fixed_four_node_rollup" >:: case_emit_mermaid_draws_the_fixed_four_node_rollup;
       "case_emit_ascii_writes_none_for_every_empty_section" >:: case_emit_ascii_writes_none_for_every_empty_section;
       "case_emit_ascii_keeps_wave_dep_and_starved_order_in_a_richer_rollup" >:: case_emit_ascii_keeps_wave_dep_and_starved_order_in_a_richer_rollup;
       "case_emit_mermaid_keeps_wave_dep_and_starved_order_in_a_richer_rollup" >:: case_emit_mermaid_keeps_wave_dep_and_starved_order_in_a_richer_rollup;
       "case_diagram_waves_reads_a_non_list_wave_as_one_id" >:: case_diagram_waves_reads_a_non_list_wave_as_one_id;
       "case_render_table_quest_prints_the_header_and_padded_node_rows" >:: case_render_table_quest_prints_the_header_and_padded_node_rows;
       "case_render_table_quests_formats_aligned_quest_rows" >:: case_render_table_quests_formats_aligned_quest_rows;
       "case_render_table_node_prints_the_summary_line_and_change_rows" >:: case_render_table_node_prints_the_summary_line_and_change_rows;
       "case_render_table_node_marks_missing_fields_none_dash_and_unknown" >:: case_render_table_node_marks_missing_fields_none_dash_and_unknown;
       "case_merge_warnings_preserves_structured_objects_under_version_ahead" >:: case_merge_warnings_preserves_structured_objects_under_version_ahead;
       "case_first_ts_of_text_extracts_first_ledger_timestamp" >:: case_first_ts_of_text_extracts_first_ledger_timestamp;
       "case_node_json_include_changes_false_skips_git_diff_and_emits_null" >:: case_node_json_include_changes_false_skips_git_diff_and_emits_null;
       "case_node_verdict_emits_history_while_node_json_stays_slim" >:: case_node_verdict_emits_history_while_node_json_stays_slim;
       "case_node_tldr_surfaces_in_json_table_and_tree_while_preserving_golden" >:: case_node_tldr_surfaces_in_json_table_and_tree_while_preserving_golden;
       "case_node_json_surfaces_approval_decider_distinctly" >:: case_node_json_surfaces_approval_decider_distinctly;
     ])
