(* Unit & QCheck2 tests for src/tool/tool.ml (bp3_tool):
   Dewey 4-class HTTP exit mapping, HTTP JSON Response envelope validation,
   canonical health & schema payload decoding, probe exit-code parity,
   <=4096B / <=24-verb teach-card rendering, YAML-frontmattered SKILL.md
   generation with marker strictly disjoint from Skills.notice_prefix,
   and JSON/table formatters. *)
open OUnit2

let has s sub =
  try ignore (Str.search_forward (Str.regexp_string sub) s 0); true
  with Not_found -> false

let case_exit_class_of_http_status _ =
  List.iter (fun st -> assert_equal 0 (Tool.exit_class_of_http_status st)) [ 200; 201; 202; 204; 299 ];
  List.iter (fun st -> assert_equal 2 (Tool.exit_class_of_http_status st)) [ 400; 401; 403; 404; 409; 422; 451 ];
  List.iter (fun st -> assert_equal 3 (Tool.exit_class_of_http_status st)) [ 408; 424; 429; 502; 503; 504 ];
  List.iter (fun st -> assert_equal 1 (Tool.exit_class_of_http_status st)) [ 500; 501; 505; 599 ]

let case_validate_http_envelope _ =
  (match Tool.validate_http_envelope {|{"ok":true,"status":200,"data":{"status":"ok"}}|} with
   | Tool.Envelope_ok { status = 200; _ } -> ()
   | _ -> assert_failure "expected Envelope_ok 200");
  (match Tool.validate_http_envelope
           {|{"ok":false,"status":424,"error":{"code":"E_AGENT_FAILED","facts":{},"guidance":"retry"}}|} with
   | Tool.Envelope_err { status = 424; code = "E_AGENT_FAILED"; guidance = "retry" } -> ()
   | _ -> assert_failure "expected Envelope_err 424");
  (* Malformed / mismatched envelopes *)
  List.iter (fun raw ->
    match Tool.validate_http_envelope raw with
    | Tool.Envelope_invalid _ -> ()
    | _ -> assert_failure ("expected Envelope_invalid for: " ^ raw))
    [ "";
      "not json";
      "[]";
      {|{"ok":true,"status":500,"data":{}}|};
      {|{"ok":true,"status":200}|};
      {|{"ok":false,"status":200,"error":{"code":"E_X","facts":{},"guidance":"g"}}|};
      {|{"ok":false,"status":400,"error":{"code":"","facts":{},"guidance":"g"}}|};
      {|{"ok":false,"status":400,"error":{"code":"E_X","facts":{},"guidance":""}}|};
      {|{"ok":false,"status":400,"error":{"code":"E_X","guidance":"g"}}|} ]

let case_health_schema_and_probe_parity _ =
  let ok_health = {|{"ok":true,"status":200,"data":{"status":"ok","version":"0.1.0","binary":"dewey"}}|} in
  (match Tool.validate_probe_response ~exit_code:0 ~stdout:ok_health with
   | Ok (200, data) ->
       (match Tool.validate_health_data data with
        | Ok detail -> assert_bool "mentions dewey" (has detail "binary=dewey")
        | Error e -> assert_failure ("health data failed: " ^ e))
   | _ -> assert_failure "expected Ok (200, data)");
  (* Exit code mismatch rejected *)
  (match Tool.validate_probe_response ~exit_code:1 ~stdout:ok_health with
   | Error (Some 200, msg) -> assert_bool "mentions exit code mismatch" (has msg "exit code 1 != expected 0")
   | _ -> assert_failure "expected exit mismatch Error");
  (* Missing required health key rejected *)
  (match Tool.validate_health_data (`Assoc [ ("status", `String "ok"); ("version", `String "0.1.0") ]) with
   | Error msg -> assert_bool "mentions binary" (has msg "binary")
   | Ok _ -> assert_failure "expected missing binary error");
  (* Live dewey-shaped schema parses cleanly including optional verb_docs & string config_lookup *)
  let dewey_schema =
    Yojson.Safe.from_string
      {|{
        "version": "0.1.0",
        "verbs": ["health", "schema", "search"],
        "verb_docs": [{"name": "search", "summary": "Full-text search", "usage": "dw search <q>", "example": "dw search ocaml"}],
        "error_codes": ["E_USAGE", "E_NOT_FOUND"],
        "exit_codes": {"2xx": 0, "4xx": 2, "424": 3, "500": 1},
        "env_precedence": ["DEWEY_DB_PATH"],
        "config_lookup": "--config > DEWEY_CONFIG > ./dewey.json"
      }|} in
  (match Tool.parse_schema_doc dewey_schema with
   | Ok sd ->
       assert_equal "0.1.0" sd.sd_version;
       assert_equal [ "health"; "schema"; "search" ] sd.sd_verbs;
       assert_equal 1 (List.length sd.sd_verb_docs);
       assert_equal [ "--config > DEWEY_CONFIG > ./dewey.json" ] sd.sd_config_lookup
   | Error e -> assert_failure ("expected valid schema: " ^ e));
  (* Missing exit_codes key (e.g. legacy exit_map) rejected *)
  let bad_schema =
    Yojson.Safe.from_string
      {|{"version":"0.1.0","verbs":["health"],"error_codes":["E_USAGE"],"exit_map":{"2xx":0}}|} in
  (match Tool.parse_schema_doc bad_schema with
   | Error msg -> assert_bool "mentions exit_codes" (has msg "exit_codes")
   | Ok _ -> assert_failure "expected exit_codes required error")

let case_teach_card_caps_and_skill_marker_disjoint _ =
  let many_verbs = List.init 40 (fun i -> Printf.sprintf "verb-%02d" i) in
  let sd : Tool.schema_doc = {
    sd_version = "0.2.0";
    sd_verbs = many_verbs;
    sd_verb_docs = [];
    sd_error_codes = [ "E_USAGE"; "E_NOT_FOUND" ];
    sd_exit_codes = [ ("2xx", 0); ("4xx", 2); ("424", 3); ("500", 1) ];
    sd_env_lines = [ "TOOL_DB > ./tool.sqlite" ];
    sd_config_lookup = [];
    sd_data_wire = [];
  } in
  let invs = [ { Concepts.inv_id = "stdout-http-json"; inv_rule = "One JSON envelope on stdout."; inv_enforced_by = None } ] in
  let (src, card) =
    Tool.render_teach_card ~name:"big-tool" ~bin:"big" ~summary:"A big tool."
      ~invariants:invs ~schema_opt:(Some sd) in
  assert_equal Tool.Live_schema src;
  assert_bool "card <= 4096 bytes" (String.length card <= Tool.max_teach_card_bytes);
  assert_bool "scopes Dewey contract to health & schema discovery probes"
    (has card "## Discovery probe wire contract (health & schema — Dewey 4-class HTTP JSON)");
  assert_bool "renders separate Exit codes section" (has card "## Exit codes\n`2xx -> 0`, `4xx -> 2`, `424 -> 3`, `500 -> 1`");
  assert_bool "omits Data wire contract when sd_data_wire is empty" (not (has card "## Data wire contract"));
  assert_bool "contains +16 more overflow line" (has card "+16 more");
  assert_bool "contains verb-23" (has card "`verb-23`");
  assert_bool "omits verb-24" (not (has card "`verb-24`"));
  (* Offline fallback *)
  let (fb_src, fb_card) =
    Tool.render_teach_card ~name:"off-tool" ~bin:"off" ~summary:"Offline summary."
      ~invariants:invs ~schema_opt:None in
  assert_equal Tool.Context_fallback fb_src;
  assert_bool "mentions context.json fallback" (has fb_card "context.json fallback");
  assert_bool "offline fallback omits unverified Dewey probe wire section"
    (not (has fb_card "Dewey 4-class HTTP JSON") && not (has fb_card "## Discovery probe wire contract"));
  (* Generated SKILL.md has YAML frontmatter + marker AFTER closing --- and NEVER matches Skills.notice_prefix *)
  let skill = Tool.render_teach_skill ~name:"big-tool" ~description:"Line1\n\"quoted\"" ~body:card in
  let lines = String.split_on_char '\n' skill in
  assert_equal "---" (List.nth lines 0);
  assert_equal "name: big-tool" (List.nth lines 1);
  assert_bool "yaml description quoted single line" (has (List.nth lines 2) "description: \"Line1 \\\"quoted\\\"\"");
  assert_equal "---" (List.nth lines 3);
  assert_bool "marker immediately after closing ---"
    (String.starts_with ~prefix:Tool.tool_marker_prefix (List.nth lines 4));
  assert_bool "has_tool_generated_marker true" (Tool.has_tool_generated_marker skill);
  assert_bool "Skills.has_generated_notice false" (not (Skills.has_generated_notice skill));
  (* Authored skill with existing YAML frontmatter gets marker after closing --- without duplicating frontmatter *)
  let authored = "---\nname: dewey\ndescription: \"Authored skill\"\n---\n# Dewey\nBody.\n" in
  let rendered_authored = Tool.render_teach_skill ~name:"dewey" ~description:"ignored" ~body:authored in
  let alines = String.split_on_char '\n' rendered_authored in
  assert_equal "---" (List.nth alines 0);
  assert_equal "---" (List.nth alines 3);
  assert_bool "marker placed after closing --- on authored skill"
    (String.starts_with ~prefix:Tool.tool_marker_prefix (List.nth alines 4));
  assert_bool "authored skill never matches Skills.notice_prefix" (not (Skills.has_generated_notice rendered_authored))

let case_mixed_envelope_data_wire_and_exit_codes _ =
  let mixed_schema =
    Yojson.Safe.from_string
      {|{
        "version": "0.9.0",
        "verbs": ["health", "schema", "plan"],
        "verb_docs": [{"name": "plan", "summary": "Plan the day", "usage": "esc3 plan"}],
        "error_codes": ["E_USAGE", "E_CONFLICT"],
        "exit_codes": {"ok": 0, "usage": 2, "internal": 1},
        "data_wire_format": [
          "ok: {\"ok\":true,\"data\":...}",
          "err: {\"ok\":false,\"error\":{\"code\":\"E_*\",\"message\":\"...\",\"facts\":{},\"hint\":\"...\"}}"
        ]
      }|} in
  (match Tool.parse_schema_doc mixed_schema with
   | Error e -> assert_failure ("expected mixed schema to parse: " ^ e)
   | Ok sd ->
       assert_equal 2 (List.length sd.sd_data_wire);
       assert_equal [ ("ok", 0); ("usage", 2); ("internal", 1) ] sd.sd_exit_codes;
       let (src, card) =
         Tool.render_teach_card ~name:"esc3" ~bin:"esc3" ~summary:"Daily planner."
           ~invariants:[] ~schema_opt:(Some sd) in
       assert_equal Tool.Live_schema src;
       assert_bool "card <= 4096 bytes" (String.length card <= Tool.max_teach_card_bytes);
       assert_bool "probe wire scoped to health & schema"
         (has card "## Discovery probe wire contract (health & schema — Dewey 4-class HTTP JSON)");
       assert_bool "probe wire keeps fixed Dewey probe exit line"
         (has card "- probe exit codes: `2xx -> 0` (ok), `4xx -> 2`");
       assert_bool "renders Data wire contract"
         (has card "## Data wire contract" && has card "\"hint\":\"...\"");
       assert_bool "renders declared Exit codes separately"
         (has card "## Exit codes\n`ok -> 0`, `usage -> 2`, `internal -> 1`"));
  (* Scalar string data_wire_format also supported *)
  let scalar_schema =
    Yojson.Safe.from_string
      {|{"version":"0.1.0","verbs":["health"],"error_codes":["E_USAGE"],"exit_codes":{"ok":0},"data_wire_format":"NDJSON lines on stdout"}|} in
  (match Tool.parse_schema_doc scalar_schema with
   | Ok sd -> assert_equal [ "NDJSON lines on stdout" ] sd.sd_data_wire
   | Error e -> assert_failure ("expected scalar data_wire_format to parse: " ^ e));
  (* Malformed data_wire_format rejected loudly *)
  List.iter (fun bad_val ->
    let j =
      Yojson.Safe.from_string
        (Printf.sprintf
           {|{"version":"0.1.0","verbs":["health"],"error_codes":["E_USAGE"],"exit_codes":{"ok":0},"data_wire_format":%s}|}
           bad_val) in
    match Tool.parse_schema_doc j with
    | Error msg -> assert_bool "mentions data_wire_format" (has msg "data_wire_format")
    | Ok _ -> assert_failure ("expected malformed data_wire_format error for: " ^ bad_val))
    [ "123"; {|""|}; {|"   "|}; {|[""]|}; {|[123]|}; "{}" ]

let case_json_and_table_formatters _ =
  let entries = [
    { Tool.ce_name = "dewey"; ce_root = "/tmp/dewey"; ce_lifecycle = Backpack.Alpha;
      ce_domains = [ Backpack.Llm_tool; Backpack.Web_automation ];
      ce_bin = "dewey"; ce_bin_resolved = Some "/tmp/dewey/bin/dewey";
      ce_summary = "Local library CLI."; ce_skill_path = None };
  ] in
  let lj = Tool.list_to_json entries in
  assert_equal (`Bool true) (Yojson.Safe.Util.member "ok" lj);
  let first = Yojson.Safe.Util.(lj |> member "tools" |> to_list |> List.hd) in
  assert_equal (`List [ `String "llm-tool"; `String "web-automation" ])
    (Yojson.Safe.Util.member "domains" first);
  assert_equal `Null (Yojson.Safe.Util.member "domain" first);
  let tbl = Tool.format_list_table entries in
  assert_bool "list table has header" (has tbl "TOOL");
  assert_bool "list table has dewey" (has tbl "dewey");
  let reports = [
    { Tool.cr_name = "dewey"; cr_bin = "dewey"; cr_ok = true;
      cr_checks = [
        { ci_name = "binary"; ci_ok = true; ci_status = None; ci_detail = "/tmp/dewey/bin/dewey" };
        { ci_name = "health"; ci_ok = true; ci_status = Some 200; ci_detail = "ok" };
        { ci_name = "schema"; ci_ok = true; ci_status = Some 200; ci_detail = "3 verbs" };
        { ci_name = "context"; ci_ok = true; ci_status = None; ci_detail = "valid" };
      ] };
  ] in
  let cj = Tool.check_to_json reports in
  assert_equal (`Bool true) (Yojson.Safe.Util.member "ok" cj);
  let ctbl = Tool.format_check_table reports in
  assert_bool "check table has PASS" (has ctbl "PASS");
  assert_bool "check table has HTTP 200" (has ctbl "[HTTP 200]")

(* ---------- QCheck2 laws ---------- *)

let law_exit_class_total_over_http_codes =
  QCheck2.Test.make ~count:300 ~name:"law_exit_class_total_over_http_codes"
    (QCheck2.Gen.int_range 100 599)
    (fun st ->
       let cls = Tool.exit_class_of_http_status st in
       (cls = 0 || cls = 1 || cls = 2 || cls = 3)
       && (if st >= 200 && st <= 299 then cls = 0
           else if List.mem st [ 408; 424; 429; 502; 503; 504 ] then cls = 3
           else if st >= 400 && st <= 499 then cls = 2
           else cls = 1))

let law_teach_card_always_under_4096_bytes =
  let open QCheck2.Gen in
  let gen_word =
    let ch = oneof [ char_range 'a' 'z'; char_range '0' '9'; return '-' ] in
    map (fun s -> "v" ^ s) (string_size ~gen:ch (int_range 1 40)) in
  let gen = pair (list_size (int_range 1 80) gen_word) (string_size ~gen:(char_range 'a' 'z') (int_range 1 400)) in
  QCheck2.Test.make ~count:150 ~name:"law_teach_card_always_under_4096_bytes" gen
    (fun (verbs, summary) ->
       let sd : Tool.schema_doc = {
         sd_version = "1.0.0";
         sd_verbs = verbs;
         sd_verb_docs = List.map (fun v ->
           { Tool.vd_name = v; vd_summary = summary; vd_usage = "tool " ^ v; vd_example = "" }) verbs;
         sd_error_codes = [ "E_USAGE"; "E_NOT_FOUND"; "E_IO" ];
         sd_exit_codes = [ ("2xx", 0); ("4xx", 2); ("500", 1) ];
         sd_env_lines = [ "TOOL_ENV=" ^ summary ];
         sd_config_lookup = [ summary ];
         sd_data_wire = [ summary ];
       } in
       let (_src, card) =
         Tool.render_teach_card ~name:"demo" ~bin:"demo" ~summary
           ~invariants:[] ~schema_opt:(Some sd) in
       String.length card <= Tool.max_teach_card_bytes)

let law_teach_skill_marker_disjoint_from_skills_notice =
  let open QCheck2.Gen in
  let gen_s = string_size ~gen:(oneof [ char_range 'a' 'z'; return ' '; return '\n'; return '"' ]) (int_range 0 80) in
  QCheck2.Test.make ~count:200 ~name:"law_teach_skill_marker_disjoint_from_skills_notice"
    (pair gen_s gen_s)
    (fun (desc, body) ->
       let rendered = Tool.render_teach_skill ~name:"demo-tool" ~description:desc ~body in
       Tool.has_tool_generated_marker rendered
       && not (Skills.has_generated_notice rendered))

let rec rm_rf path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | st ->
      (match st.Unix.st_kind with
       | Unix.S_DIR ->
           Array.iter (fun name -> rm_rf (Filename.concat path name)) (Sys.readdir path);
           Unix.rmdir path
       | _ -> Unix.unlink path)

let case_version_normalization_and_check_one_parity _ =
  assert_equal "0.2.0" (Tool.normalize_version "v0.2.0");
  assert_equal "0.2.0" (Tool.normalize_version " 0.2.0 ");
  assert_equal "vnext" (Tool.normalize_version "vnext");
  assert_bool "v-prefix equals bare" (Tool.versions_equal "v0.2.0" "0.2.0");
  assert_bool "exact mismatch rejected" (not (Tool.versions_equal "0.1.0" "0.2.0"));
  assert_bool "substring mismatch rejected" (not (Tool.versions_equal "1.13.2" "1.13.20"));
  assert_bool "empty rejected" (not (Tool.versions_equal "" ""));
  let tmp = Filename.concat (Filename.get_temp_dir_name ()) (Printf.sprintf "bp3-tool-ver-%d" (Unix.getpid ())) in
  Util.mkdir_p (Filename.concat tmp "bin");
  Fun.protect
    ~finally:(fun () -> rm_rf tmp)
    (fun () ->
      let write_script body =
        let p = Filename.concat tmp "bin/fx" in
        let oc = open_out_bin p in
        Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc body);
        Unix.chmod p 0o755;
        p in
      let mk_lt bin_path =
        let cfg : Backpack.t = {
          version = 1; repo = "fx"; lifecycle = Backpack.Alpha; lifecycle_note = None;
          domains = [ Backpack.Llm_tool ]; tool = None; uses_tools = []; provides = [];
          requires = []; deployment = None; planning_passes = Backpack.default_planning_passes;
          execution_gate = None; execution_fast_gate = None; execution_graders = Backpack.default_execution_graders;
          warden_grade_wall_s = None; release_target = None; release_auto_land = None;
        } in
        { Tool_io.lt_name = "fx"; lt_root = tmp; lt_backpack = cfg; lt_bin = "fx";
          lt_bin_resolved = Some bin_path; lt_skill_path = None; lt_skills_dir = None;
          lt_context = Ok (Some { Context_spec.version = 1; repo = "fx"; summary = "fx";
            terms = { Context_spec.tc_terms = []; tc_namespaces = []; tc_invariants = [] };
            rules = { Context_spec.rc_languages = []; rc_data_ext = []; rc_data_files = [];
                      rc_surfaces_cli = []; rc_surfaces_skills = ""; rc_surfaces_harnesses = [];
                      rc_surfaces_forbidden = []; rc_rules = []; rc_signoffs = [] };
            grading = None; craft = None; claims = None }) } in
      let item_named name (r : Tool.check_report) =
        List.find (fun (c : Tool.check_item) -> c.ci_name = name) r.cr_checks in
      (* 1. Both probes match v0.2.0 -> ok *)
      let p1 = write_script {|#!/bin/sh
case "$1" in
  health) printf '{"ok":true,"status":200,"data":{"status":"ok","version":"0.2.0","binary":"fx"}}\n' ;;
  schema) printf '{"ok":true,"status":200,"data":{"version":"v0.2.0","verbs":["health","schema"],"error_codes":["E_USAGE"],"exit_codes":{"ok":0}}}\n' ;;
esac
|} in
      let r1 = Tool_io.check_one ~expected_version:"v0.2.0" (mk_lt p1) in
      assert_bool "matching v0.2.0 passes" r1.cr_ok;
      (* 2. Stale 0.1.0 against expected v0.2.0 fails BOTH health and schema *)
      let r_stale = Tool_io.check_one ~expected_version:"v0.3.0" (mk_lt p1) in
      assert_bool "stale fails overall" (not r_stale.cr_ok);
      assert_bool "health fails on stale" (not (item_named "health" r_stale).ci_ok);
      assert_bool "schema fails on stale" (not (item_named "schema" r_stale).ci_ok);
      (* 3. Health=0.1.0 vs schema=0.2.0 fails even with expected_version=None *)
      let p2 = write_script {|#!/bin/sh
case "$1" in
  health) printf '{"ok":true,"status":200,"data":{"status":"ok","version":"0.1.0","binary":"fx"}}\n' ;;
  schema) printf '{"ok":true,"status":200,"data":{"version":"0.2.0","verbs":["health","schema"],"error_codes":["E_USAGE"],"exit_codes":{"ok":0}}}\n' ;;
esac
|} in
      let r2 = Tool_io.check_one (mk_lt p2) in
      assert_bool "health!=schema fails without expected_version" (not r2.cr_ok);
      assert_bool "schema reports health mismatch" (has (item_named "schema" r2).ci_detail "!= health 0.1.0");
      (* 4. Surviving probe still catches stale version when sibling probe fails decode/exit *)
      let p3 = write_script {|#!/bin/sh
case "$1" in
  health) printf '{"ok":true,"status":200,"data":{"status":"ok","version":"0.1.0","binary":"fx"}}\n' ;;
  schema) printf 'not-json\n'; exit 1 ;;
esac
|} in
      let r3 = Tool_io.check_one ~expected_version:"0.2.0" (mk_lt p3) in
      assert_bool "partial probe fails overall" (not r3.cr_ok);
      assert_bool "surviving health still flagged stale" (not (item_named "health" r3).ci_ok);
      assert_bool "health detail names expected 0.2.0" (has (item_named "health" r3).ci_detail "expected 0.2.0"))

let () =
  run_test_tt_main
    ("tool" >::: [
       "case_exit_class_of_http_status" >:: case_exit_class_of_http_status;
       "case_validate_http_envelope" >:: case_validate_http_envelope;
       "case_health_schema_and_probe_parity" >:: case_health_schema_and_probe_parity;
       "case_version_normalization_and_check_one_parity" >:: case_version_normalization_and_check_one_parity;
       "case_teach_card_caps_and_skill_marker_disjoint" >:: case_teach_card_caps_and_skill_marker_disjoint;
       "case_mixed_envelope_data_wire_and_exit_codes" >:: case_mixed_envelope_data_wire_and_exit_codes;
       "case_json_and_table_formatters" >:: case_json_and_table_formatters;
       QCheck_ounit.to_ounit2_test law_exit_class_total_over_http_codes;
       QCheck_ounit.to_ounit2_test law_teach_card_always_under_4096_bytes;
       QCheck_ounit.to_ounit2_test law_teach_skill_marker_disjoint_from_skills_notice;
     ])
