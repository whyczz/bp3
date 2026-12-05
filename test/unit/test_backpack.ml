(* Unit & QCheck2 tests for src/quest/backpack.ml (manifest.1 + core.1):
   strict backpack.json parsing, required lifecycle (alpha|beta|prod),
   optional lifecycle_note, validation refusals, <= 15-line budget,
   and serialize->parse round-trip law. *)
open OUnit2

let expect_ok = function
  | Ok v -> v
  | Error e -> assert_failure ("expected Ok, got Error: " ^ e)

let expect_err substr = function
  | Ok _ -> assert_failure ("expected Error containing " ^ substr ^ ", got Ok")
  | Error e ->
      let has =
        try ignore (Str.search_forward (Str.regexp_string substr) e 0); true
        with Not_found -> false in
      assert_bool ("error " ^ e ^ " should contain " ^ substr) has

let case_minimal_manifest _ =
  let cfg = expect_ok (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha"}|}) in
  assert_equal 1 cfg.version;
  assert_equal "bp3" cfg.repo;
  assert_equal Backpack.Alpha cfg.lifecycle;
  assert_equal None cfg.lifecycle_note;
  assert_equal None cfg.grade_gate;
  assert_equal Backpack.default_grade_roles cfg.grade_roles;
  assert_equal None cfg.warden_grade_wall_s;
  assert_equal None cfg.release_target

let case_grade_roles_overrides_and_refusals _ =
  let txt = {|{
  "version": 1,
  "repo": "bp3",
  "lifecycle": "alpha",
  "grade": {
    "gate": "make check-full",
    "roles": {
      "standard": { "correctness": "flash", "craft": "pro" },
      "high-blast-radius": { "correctness": "flash", "craft": "pro", "red-chair": "pro" }
    }
  }
}|} in
  let cfg = expect_ok (Backpack.parse txt) in
  assert_equal [ (Backpack.Correctness, Backpack.Flash) ] cfg.grade_roles.gr_micro;
  assert_equal [ (Backpack.Correctness, Backpack.Flash); (Backpack.Craft, Backpack.Pro) ] cfg.grade_roles.gr_standard;
  assert_equal [ (Backpack.Correctness, Backpack.Flash) ] cfg.grade_roles.gr_mechanical_delta;
  (* Legacy flash_lite still parses when explicitly present in historical manifests *)
  let legacy_fl = expect_ok (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","grade":{"roles":{"mechanical_delta":{"correctness":"flash_lite"}}}}|}) in
  assert_equal [ (Backpack.Correctness, Backpack.Flash_lite) ] legacy_fl.grade_roles.gr_mechanical_delta;
  assert_equal [ (Backpack.Correctness, Backpack.Flash) ] (Backpack.roles_for_lane ~roles:Backpack.default_grade_roles "mechanical_delta");
  assert_equal [ (Backpack.Correctness, Backpack.Flash); (Backpack.Craft, Backpack.Flash) ] (Backpack.roles_for_lane ~roles:Backpack.default_grade_roles "standard");
  assert_equal [ (Backpack.Correctness, Backpack.Flash); (Backpack.Craft, Backpack.Pro); (Backpack.Red_chair, Backpack.Pro) ] (Backpack.roles_for_lane ~roles:Backpack.default_grade_roles "high-blast-radius");
  let j = Backpack.to_json cfg in
  assert_equal (`String "pro")
    (Yojson.Safe.Util.(j |> member "grade" |> member "roles" |> member "standard" |> member "craft"));
  expect_err "unknown key grade.roles.bogus"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","grade":{"roles":{"bogus":{"correctness":"flash"}}}}|});
  expect_err "unknown key grade.roles.standard.style"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","grade":{"roles":{"standard":{"style":"flash"}}}}|});
  expect_err "invalid model tier"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","grade":{"roles":{"standard":{"craft":"ultra"}}}}|});
  expect_err "must be a non-empty object"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","grade":{"roles":{"micro":{}}}}|});
  (* Applicative accumulation: invalid role AND invalid tier in one pass report BOTH errors *)
  let multi =
    Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","grade":{"roles":{"micro":{"style":"ultra"},"standard":{"craft":"mega"}}}}|} in
  expect_err "unknown key grade.roles.micro.style" multi;
  expect_err "invalid model tier \"ultra\"" multi;
  expect_err "invalid model tier \"mega\"" multi;
  (* Order-insensitive default comparison: reordered default keys do not emit redundant "roles" *)
  let reordered =
    expect_ok (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","grade":{"roles":{"standard":{"craft":"flash","correctness":"flash"}}}}|}) in
  assert_bool "reordered default roles should not serialize roles"
    (not (try ignore (Str.search_forward (Str.regexp_string "\"roles\"") (Backpack.render reordered) 0); true with Not_found -> false))

let case_predictor_full_manifest _ =
  let txt = {|{
  "version": 1,
  "repo": "predictor",
  "lifecycle": "beta",
  "lifecycle_note": "Dogfooding on paper desks; trailing version optional.",
  "grade": { "gate": "dune build --root . @fmt && dune test --root . --force 4>&-" },
  "warden": { "grade_wall_s": 600 },
  "release": { "target": "master" }
}|} in
  let cfg = expect_ok (Backpack.parse txt) in
  assert_equal 1 cfg.version;
  assert_equal "predictor" cfg.repo;
  assert_equal Backpack.Beta cfg.lifecycle;
  assert_equal (Some "Dogfooding on paper desks; trailing version optional.") cfg.lifecycle_note;
  assert_equal (Some "dune build --root . @fmt && dune test --root . --force 4>&-") cfg.grade_gate;
  assert_equal (Some 600) cfg.warden_grade_wall_s;
  assert_equal (Some "master") cfg.release_target

let case_all_lifecycles_and_escapes_preserved _ =
  List.iter (fun (raw, want) ->
    let txt = Printf.sprintf {|{"version":1,"repo":"demo-repo","lifecycle":%S,"grade":{"gate":"sh -c \"echo ok # keep\" && echo \\done"}}|} raw in
    let cfg = expect_ok (Backpack.parse txt) in
    assert_equal want cfg.lifecycle;
    assert_equal raw (Backpack.lifecycle_to_string cfg.lifecycle);
    assert_equal (Some "sh -c \"echo ok # keep\" && echo \\done") cfg.grade_gate)
    [ ("alpha", Backpack.Alpha); ("beta", Backpack.Beta); ("prod", Backpack.Prod) ]

let case_render_default_under_15_lines_and_parses _ =
  let txt =
    Backpack.render_default ~repo:"bp3" ~target:"master"
      ~lifecycle:Backpack.Alpha ~lifecycle_note:"Wright Brothers shop" () in
  let nlines = List.length (String.split_on_char '\n' (String.trim txt)) in
  assert_bool ("expected <= 15 lines, got " ^ string_of_int nlines) (nlines <= 15);
  let cfg = expect_ok (Backpack.parse txt) in
  assert_equal "bp3" cfg.repo;
  assert_equal Backpack.Alpha cfg.lifecycle;
  assert_equal (Some "Wright Brothers shop") cfg.lifecycle_note;
  assert_equal (Some "make check-full") cfg.grade_gate;
  assert_equal (Some 300) cfg.warden_grade_wall_s;
  assert_equal (Some "master") cfg.release_target

let case_validation_refusals _ =
  expect_err "missing required key: version" (Backpack.parse {|{"repo":"bp3","lifecycle":"alpha"}|});
  expect_err "missing required key: repo" (Backpack.parse {|{"version":1,"lifecycle":"alpha"}|});
  expect_err "missing required key: lifecycle" (Backpack.parse {|{"version":1,"repo":"bp3"}|});
  expect_err "invalid lifecycle" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"staging"}|});
  expect_err "lifecycle must be a string" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":1}|});
  expect_err "lifecycle_note must be non-empty" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","lifecycle_note":"   "}|});
  expect_err "lifecycle_note must be a string" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","lifecycle_note":42}|});
  expect_err "unsupported version 2" (Backpack.parse {|{"version":2,"repo":"bp3","lifecycle":"alpha"}|});
  expect_err "unknown key extra" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","extra":1}|});
  expect_err "unknown key warden.grade_wall" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","warden":{"grade_wall":600}}|});
  expect_err "duplicate key repo" (Backpack.parse {|{"version":1,"repo":"a","repo":"b","lifecycle":"alpha"}|});
  expect_err "duplicate key grade.gate" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","grade":{"gate":"a","gate":"b"}}|});
  expect_err "grade_wall_s must be > 0" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","warden":{"grade_wall_s":0}}|});
  expect_err "grade_wall_s must be > 0" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","warden":{"grade_wall_s":-5}}|});
  expect_err "must be an integer" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","warden":{"grade_wall_s":"600"}}|});
  expect_err "malformed JSON" (Backpack.parse {|{"version":1,"repo":"bp3|});
  expect_err "root must be a JSON object" (Backpack.parse "[1,2]");
  expect_err "non-empty slug" (Backpack.parse {|{"version":1,"repo":"has space","lifecycle":"alpha"}|});
  expect_err "non-empty branch" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","release":{"target":"bad branch"}}|});
  expect_err "must be non-empty" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","grade":{"gate":"   "}}|})

let case_applicative_multi_error_accumulation _ =
  let res =
    Backpack.parse {|{
      "version": 9,
      "repo": "has space",
      "lifecycle": "staging",
      "warden": { "grade_wall_s": 0 },
      "release": { "target": "bad branch" }
    }|} in
  expect_err "unsupported version 9" res;
  expect_err "non-empty slug" res;
  expect_err "invalid lifecycle" res;
  expect_err "grade_wall_s must be > 0" res;
  expect_err "non-empty branch" res

let case_warning_and_json_shape _ =
  let w = Backpack.warning_no_repo_config () in
  assert_equal (`String Names.w_no_repo_config) (Yojson.Safe.Util.member "code" w);
  let cfg = Backpack.default_config ~repo:"bp3" ~target:"master" ~lifecycle:Backpack.Prod ~lifecycle_note:"live" () in
  let j = Backpack.to_json cfg in
  assert_equal (`Int 1) (Yojson.Safe.Util.member "version" j);
  assert_equal (`String "bp3") (Yojson.Safe.Util.member "repo" j);
  assert_equal (`String "prod") (Yojson.Safe.Util.member "lifecycle" j);
  assert_equal (`String "live") (Yojson.Safe.Util.member "lifecycle_note" j);
  assert_equal (`Int 300) (Yojson.Safe.Util.(j |> member "warden" |> member "grade_wall_s"))

let gen_slug =
  let open QCheck2.Gen in
  let ch = oneof [ char_range 'a' 'z'; char_range '0' '9'; return '-' ] in
  map (fun s -> "r" ^ s) (string_size ~gen:ch (int_range 0 12))

let gen_gate =
  let open QCheck2.Gen in
  let ch = oneof [ char_range 'a' 'z'; char_range '0' '9';
                   oneof_list [ ' '; '-'; '_'; '.'; '/'; '&'; '|'; '#'; '"'; '\\'; '='; '>' ] ] in
  map (fun s -> "cmd " ^ s) (string_size ~gen:ch (int_range 0 30))

let gen_lifecycle =
  QCheck2.Gen.oneof_list [ Backpack.Alpha; Backpack.Beta; Backpack.Prod ]

let gen_tier =
  QCheck2.Gen.oneof_list [ Backpack.Flash_lite; Backpack.Flash; Backpack.Pro ]

let gen_role_map =
  let open QCheck2.Gen in
  let* t1 = gen_tier in
  let* has_craft = bool in
  let* t2 = gen_tier in
  let* has_rc = bool in
  let* t3 = gen_tier in
  return
    ([ (Backpack.Correctness, t1) ]
     @ (if has_craft then [ (Backpack.Craft, t2) ] else [])
     @ (if has_rc then [ (Backpack.Red_chair, t3) ] else []))

let gen_grade_roles =
  let open QCheck2.Gen in
  let* use_default = bool in
  if use_default then return Backpack.default_grade_roles
  else
    let* gr_micro = gen_role_map in
    let* gr_standard = gen_role_map in
    let* gr_high_blast_radius = gen_role_map in
    let* gr_mechanical_delta = gen_role_map in
    return { Backpack.gr_micro; gr_standard; gr_high_blast_radius; gr_mechanical_delta }

let gen_cfg =
  let open QCheck2.Gen in
  let* repo = gen_slug in
  let* lifecycle = gen_lifecycle in
  let* lifecycle_note = option gen_gate in
  let* grade_gate = option gen_gate in
  let* grade_roles = gen_grade_roles in
  let* warden_grade_wall_s = option (int_range 1 3600) in
  let* release_target = option gen_slug in
  return { Backpack.version = 1; repo; lifecycle; lifecycle_note; grade_gate;
           grade_roles; warden_grade_wall_s; release_target }

let law_render_parse_roundtrip_and_line_cap =
  QCheck2.Test.make ~count:300 ~name:"law_render_parse_roundtrip_and_line_cap"
    gen_cfg
    (fun cfg ->
       let rendered = Backpack.render cfg in
       let nlines = List.length (String.split_on_char '\n' (String.trim rendered)) in
       match Backpack.parse rendered with
       | Ok parsed ->
           nlines <= 15
           && { parsed with grade_roles = Backpack.default_grade_roles }
              = { cfg with grade_roles = Backpack.default_grade_roles }
           && Backpack.grade_roles_equal parsed.grade_roles cfg.grade_roles
       | Error _ -> false)

let () =
  run_test_tt_main
    ("backpack" >::: [
       "case_minimal_manifest" >:: case_minimal_manifest;
       "case_grade_roles_overrides_and_refusals" >:: case_grade_roles_overrides_and_refusals;
       "case_predictor_full_manifest" >:: case_predictor_full_manifest;
       "case_all_lifecycles_and_escapes_preserved" >:: case_all_lifecycles_and_escapes_preserved;
       "case_render_default_under_15_lines_and_parses" >:: case_render_default_under_15_lines_and_parses;
       "case_validation_refusals" >:: case_validation_refusals;
       "case_applicative_multi_error_accumulation" >:: case_applicative_multi_error_accumulation;
       "case_warning_and_json_shape" >:: case_warning_and_json_shape;
       QCheck_ounit.to_ounit2_test law_render_parse_roundtrip_and_line_cap;
     ])
