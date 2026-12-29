(* Release engine unit + QCheck2 property tests (core.1). Pure: no git,
   no filesystem, no clock. *)
open OUnit2

let sv major minor patch = { Release.major; minor; patch }

let contains_sub hay needle =
  let n = String.length hay and m = String.length needle in
  if m = 0 then true
  else if m > n then false
  else
    let rec at i j = j = m || (hay.[i + j] = needle.[j] && at i (j + 1)) in
    let rec loop i = i + m <= n && (at i 0 || loop (i + 1)) in
    loop 0

(* ---------- bump & semver ---------- *)

let case_parse_bump_accepts_four_levels_and_rejects_others _ =
  assert_equal (Some Release.Major) (Release.parse_bump "major");
  assert_equal (Some Release.Minor) (Release.parse_bump "minor");
  assert_equal (Some Release.Patch) (Release.parse_bump "patch");
  assert_equal (Some Release.None_bump) (Release.parse_bump "none");
  assert_equal None (Release.parse_bump "big");
  assert_equal None (Release.parse_bump "MAJOR");
  assert_equal None (Release.parse_bump "");
  assert_equal "minor" (Release.bump_to_string Release.Minor)

let case_parse_semver_tag_is_strict _ =
  assert_equal (Some (sv 0 2 0)) (Release.parse_semver_tag "v0.2.0");
  assert_equal (Some (sv 1 12 3)) (Release.parse_semver_tag "v1.12.3");
  assert_equal (Some (sv 0 0 0)) (Release.parse_semver_tag "v0.0.0");
  assert_equal None (Release.parse_semver_tag "0.2.0");
  assert_equal None (Release.parse_semver_tag "v0.2");
  assert_equal None (Release.parse_semver_tag "v0.2.0.1");
  assert_equal None (Release.parse_semver_tag "v0.2.0-rc1");
  assert_equal None (Release.parse_semver_tag "v01.2.0");
  assert_equal None (Release.parse_semver_tag "v0.02.0");
  assert_equal None (Release.parse_semver_tag "v 0.2.0");
  assert_equal None (Release.parse_semver_tag "release-1")

let case_latest_semver_tag_uses_numeric_order_and_ignores_noise _ =
  assert_equal None (Release.latest_semver_tag []);
  assert_equal None (Release.latest_semver_tag [ "demo"; "v0.2.0-rc1"; "0.9.0" ]);
  assert_equal (Some (sv 0 10 0))
    (Release.latest_semver_tag [ "v0.2.0"; "v0.9.9"; "v0.10.0"; "misc"; "v0.10.0-alpha" ]);
  assert_equal (Some (sv 2 0 0))
    (Release.latest_semver_tag [ "v1.99.99"; "v2.0.0"; "v0.1.0" ])

let case_next_semver_covers_all_bumps_from_none_and_some _ =
  assert_equal (Some (sv 0 1 0)) (Release.next_semver None Release.Minor);
  assert_equal (Some (sv 1 0 0)) (Release.next_semver None Release.Major);
  assert_equal (Some (sv 0 0 1)) (Release.next_semver None Release.Patch);
  assert_equal None (Release.next_semver None Release.None_bump);
  assert_equal (Some (sv 0 3 0)) (Release.next_semver (Some (sv 0 2 5)) Release.Minor);
  assert_equal (Some (sv 1 0 0)) (Release.next_semver (Some (sv 0 2 5)) Release.Major);
  assert_equal (Some (sv 0 2 6)) (Release.next_semver (Some (sv 0 2 5)) Release.Patch);
  assert_equal None (Release.next_semver (Some (sv 0 2 5)) Release.None_bump)

(* ---------- GitHub remote parser ---------- *)

let case_parse_github_repo_handles_ssh_https_and_rejects_non_github _ =
  assert_equal (Some "whyczz/bp3") (Release.parse_github_repo "git@github.com:whyczz/bp3.git");
  assert_equal (Some "whyczz/bp3") (Release.parse_github_repo "git@github.com:whyczz/bp3");
  assert_equal (Some "whyczz/bp3") (Release.parse_github_repo "https://github.com/whyczz/bp3.git");
  assert_equal (Some "whyczz/bp3") (Release.parse_github_repo "https://github.com/whyczz/bp3/");
  assert_equal (Some "whyczz/bp3") (Release.parse_github_repo "ssh://git@github.com/whyczz/bp3.git");
  assert_equal None (Release.parse_github_repo "/tmp/bare.git");
  assert_equal None (Release.parse_github_repo "file:///tmp/bare.git");
  assert_equal None (Release.parse_github_repo "git@gitlab.com:whyczz/bp3.git");
  assert_equal None (Release.parse_github_repo "https://github.com/whyczz/bp3/extra");
  assert_equal None (Release.parse_github_repo "");
  assert_equal (Release.GitHub "whyczz/bp3")
    (Release.classify_remote (Some "git@github.com:whyczz/bp3.git"));
  assert_equal Release.Local_tag (Release.classify_remote (Some "/tmp/bare.git"));
  assert_equal Release.Local_tag (Release.classify_remote None)

let sample_meta = {
  Release.status = Some "active";
  bump = Some "minor";
  lifecycle = None;
  title = "quest-promote-release: atomic CAS";
  tldr = "Tie quest promotion to a semver tag and cut a GitHub Release automatically.";
  closes_tickets = Ok [];
}

(* ---------- gitx.ml version sync ---------- *)

let case_sync_bp3_version_replaces_exact_line_and_fails_closed _ =
  assert_equal (Some "0.58.0")
    (Release.extract_bp3_version_literal "let bp3_version = \"0.58.0\"");
  assert_equal (Some "1.2.3")
    (Release.extract_bp3_version_literal "  let bp3_version = \"1.2.3\"  ");
  List.iter (fun bad ->
    assert_equal ~msg:("must reject literal: " ^ bad) None
      (Release.extract_bp3_version_literal bad))
    [
      "let bp3_version = \"0.58.0\"; evil \"x\"";
      "let bp3_version = \" 0.58.0 \"";
      "let bp3_version = \"0.58.0 \"";
      "let bp3_version = \" 0.58.0\"";
      "let bp3_version = \"0.58.0\" (* comment *)";
      "let bp3_version = \"v0.58.0\"";
      "let bp3_version = \"0.58.0-rc1\"";
      "let bp3_version = \"0.02.0\"";
      "let bp3_version = \"\"";
      "let other = \"0.58.0\"";
    ];
  let src = "(* header *)\nlet bp3_version = \"0.2.0\"\nlet x = 1\n" in
  (match Release.sync_bp3_version ~new_version:"0.3.0" src with
   | Ok out ->
       assert_equal "(* header *)\nlet bp3_version = \"0.3.0\"\nlet x = 1\n" out
   | Error e -> assert_failure ("unexpected error: " ^ e));
  (match Release.sync_bp3_version ~new_version:"0.3.0" "let other = 1\n" with
   | Error _ -> ()
   | Ok _ -> assert_failure "expected missing error");
  (match Release.sync_bp3_version ~new_version:"0.3.0" "let bp3_version = \"0.2.0\"; evil \"x\"\n" with
   | Error _ -> ()
   | Ok _ -> assert_failure "expected crafted trailing code error");
  (match Release.sync_bp3_version ~new_version:"0.3.0" "let bp3_version = \" 0.2.0 \"\n" with
   | Error _ -> ()
   | Ok _ -> assert_failure "expected whitespace-padded version error");
  let dup = "let bp3_version = \"0.2.0\"\nlet bp3_version = \"0.2.0\"\n" in
  (match Release.sync_bp3_version ~new_version:"0.3.0" dup with
   | Error _ -> ()
   | Ok _ -> assert_failure "expected duplicate error")

(* ---------- What changed renderers ---------- *)

let case_render_what_changed_quest_and_commit _ =
  let meta = sample_meta in
  let nodes = [
    { Release.node_id = "node-core-1-release-engine"; state = "landed";
      commit = Some "abcdef1234567890"; subject = "feat(core.1): pure release engine" };
  ] in
  let r =
    Release.render_what_changed ~quest:"2026-11-23-quest-promote-release"
      ~tag:"v0.3.0" ~prev_tag:(Some "v0.2.0") ~meta ~nodes ~commit_subjects:[] () in
  assert_equal "v0.3.0" r.Release.tag;
  assert_bool "has title" (contains_sub r.Release.body "# v0.3.0 — quest-promote-release: atomic CAS");
  assert_bool "has tldr" (contains_sub r.Release.body "Tie quest promotion to a semver tag");
  assert_bool "has node bullet" (contains_sub r.Release.body "- `node-core-1-release-engine`: feat(core.1): pure release engine (abcdef1)");
  assert_bool "has prev tag" (contains_sub r.Release.body "Previous tag: v0.2.0");
  let r_json =
    Release.render_what_changed_for ~quest_path:"docs/quests/json-only/quest.json"
      ~quest:"json-only" ~tag:"v0.4.0" ~prev_tag:(Some "v0.3.0") ~meta ~nodes ~commit_subjects:[] () in
  assert_bool "json-only quest footer uses quest.json"
    (contains_sub r_json.Release.body "Quest: `docs/quests/json-only/quest.json`");

  let rc =
    Release.render_commit_what_changed ~sha:"1234567890abcdef"
      ~subject:"fix(hooks): handle empty payload" ~body:"Guard empty stdin."
      ~tag:"v0.3.1" ~prev_tag:(Some "v0.3.0") ~commit_subjects:[] in
  assert_equal "v0.3.1 — fix(hooks): handle empty payload" rc.Release.title;
  assert_bool "commit body" (contains_sub rc.Release.body "Guard empty stdin.");
  assert_bool "commit sha7" (contains_sub rc.Release.body "Commit: `1234567`")

(* ---------- drift classification & Makefile target check ---------- *)

let case_is_doc_only_path_and_classify_drift _ =
  let q = Some "2026-11-25-my-q" in
  assert_bool "icebox is doc_only" (Release.is_doc_only_path ~quest:q "docs/icebox/2026-11-25-foo.md");
  assert_bool "dossiers is doc_only" (Release.is_doc_only_path ~quest:q "docs/dossiers/landscape.md");
  assert_bool "other quest is doc_only" (Release.is_doc_only_path ~quest:q "docs/quests/2026-11-25-other/QUEST.md");
  assert_bool "own quest is NOT doc_only" (not (Release.is_doc_only_path ~quest:q "docs/quests/2026-11-25-my-q/QUEST.md"));
  assert_bool "bare docs/quests file is NOT doc_only" (not (Release.is_doc_only_path ~quest:q "docs/quests/README.md"));
  List.iter (fun p ->
    assert_bool ("must NOT be doc_only: " ^ p) (not (Release.is_doc_only_path ~quest:q p)))
    [ "src/quest/main.ml"; "test/worktree.sh"; "skills/quest/SKILL.md"; "AGENTS.md";
      "CLAUDE.md"; "CONSTRAINTS.md"; "Makefile"; "plans/default.yaml";
      "docs/icebox/../src/x.ml"; "/docs/icebox/a.md"; "docs/icebox/"; "" ];
  let no_blobs _ = (None, None) in
  assert_equal Release.Doc_only
    (Release.classify_drift ~quest:q ~repo_mode:"self" ~blob_pair:no_blobs
       [ "docs/icebox/a.md"; "docs/quests/other/QUEST.md" ]);
  assert_equal Release.Code
    (Release.classify_drift ~quest:q ~repo_mode:"self" ~blob_pair:no_blobs
       [ "docs/icebox/a.md"; "src/quest/main.ml" ]);
  assert_equal "none" (Release.drift_kind_to_string Release.None_drift);
  assert_equal "doc_only" (Release.drift_kind_to_string Release.Doc_only);
  assert_equal "code" (Release.drift_kind_to_string Release.Code);
  assert_bool "makefile has lint" (Release.makefile_has_target ~target:"lint" "check: lint\nlint:\n\techo ok\n");
  assert_bool "makefile lacks check-full" (not (Release.makefile_has_target ~target:"check-full" "check: lint\n"))

let case_pure_version_bump_and_classify_drift _ =
  let q = Some "2026-12-18-my-q" in
  let gitx_v1 = "(* gitx *)\nlet bp3_version = \"0.58.0\"\nlet x = 1\n" in
  let gitx_v2 = "(* gitx *)\nlet bp3_version = \"0.59.0\"\nlet x = 1\n" in
  let pair_of ~path b a p = if p = path then (b, a) else (None, None) in
  (* Positive: self-mode pure bp3_version bump + doc-only paths -> Doc_only *)
  assert_bool "self gitx pure bump"
    (Release.is_pure_version_bump ~repo_mode:"self" ~path:"src/quest/gitx.ml"
       ~before:(Some gitx_v1) ~after:(Some gitx_v2));
  assert_equal Release.Doc_only
    (Release.classify_drift ~quest:q ~repo_mode:"self"
       ~blob_pair:(pair_of ~path:"src/quest/gitx.ml" (Some gitx_v1) (Some gitx_v2))
       [ "docs/quests/other/quest.json"; "src/quest/gitx.ml" ]);
  (* Positive: host-mode pure VERSION bump (with or without trailing newline) -> Doc_only *)
  assert_bool "host VERSION pure bump with newline"
    (Release.is_pure_version_bump ~repo_mode:"host" ~path:"VERSION"
       ~before:(Some "0.58.0\n") ~after:(Some "0.59.0\n"));
  assert_bool "host VERSION pure bump without newline"
    (Release.is_pure_version_bump ~repo_mode:"host" ~path:"VERSION"
       ~before:(Some "0.58.0") ~after:(Some "0.59.0\n"));
  assert_equal Release.Doc_only
    (Release.classify_drift ~quest:q ~repo_mode:"host"
       ~blob_pair:(pair_of ~path:"VERSION" (Some "0.58.0\n") (Some "0.59.0\n"))
       [ "docs/quests/other/quest.json"; "VERSION" ]);
  (* Lazy blob_pair: never invoked for doc-only or non-candidate paths *)
  let blob_calls = ref 0 in
  let counting_pair _ = incr blob_calls; (None, None) in
  assert_equal Release.Doc_only
    (Release.classify_drift ~quest:q ~repo_mode:"self" ~blob_pair:counting_pair
       [ "docs/icebox/idea.json" ]);
  assert_equal Release.Code
    (Release.classify_drift ~quest:q ~repo_mode:"self" ~blob_pair:counting_pair
       [ "src/quest/main.ml" ]);
  assert_equal 0 !blob_calls;
  (* Negative: trailing code on bp3_version line -> Code *)
  let gitx_trailing = "(* gitx *)\nlet bp3_version = \"0.59.0\"; evil \"x\"\nlet x = 1\n" in
  assert_equal Release.Code
    (Release.classify_drift ~quest:q ~repo_mode:"self"
       ~blob_pair:(pair_of ~path:"src/quest/gitx.ml" (Some gitx_v1) (Some gitx_trailing))
       [ "src/quest/gitx.ml" ]);
  (* Negative: whitespace-padded " 0.58.0 " in gitx.ml -> Code *)
  let gitx_padded = "(* gitx *)\nlet bp3_version = \" 0.58.0 \"\nlet x = 1\n" in
  assert_equal Release.Code
    (Release.classify_drift ~quest:q ~repo_mode:"self"
       ~blob_pair:(pair_of ~path:"src/quest/gitx.ml" (Some gitx_v1) (Some gitx_padded))
       [ "src/quest/gitx.ml" ]);
  (* Negative: second line changed in gitx.ml -> Code *)
  let gitx_extra = "(* gitx *)\nlet bp3_version = \"0.59.0\"\nlet x = 2\n" in
  assert_equal Release.Code
    (Release.classify_drift ~quest:q ~repo_mode:"self"
       ~blob_pair:(pair_of ~path:"src/quest/gitx.ml" (Some gitx_v1) (Some gitx_extra))
       [ "src/quest/gitx.ml" ]);
  (* Negative: host-mode gitx.ml -> Code *)
  assert_equal Release.Code
    (Release.classify_drift ~quest:q ~repo_mode:"host"
       ~blob_pair:(pair_of ~path:"src/quest/gitx.ml" (Some gitx_v1) (Some gitx_v2))
       [ "src/quest/gitx.ml" ]);
  (* Negative: self-mode VERSION -> Code *)
  assert_equal Release.Code
    (Release.classify_drift ~quest:q ~repo_mode:"self"
       ~blob_pair:(pair_of ~path:"VERSION" (Some "0.58.0\n") (Some "0.59.0\n"))
       [ "VERSION" ]);
  (* Negative: whitespace-padded / multi-line / non-semver VERSION -> Code *)
  List.iter (fun (label, bad_ver) ->
    assert_equal ~msg:("bad VERSION must be Code: " ^ label) Release.Code
      (Release.classify_drift ~quest:q ~repo_mode:"host"
         ~blob_pair:(pair_of ~path:"VERSION" (Some "0.58.0\n") (Some bad_ver))
         [ "VERSION" ]))
    [
      ("leading space", " 0.59.0\n");
      ("trailing space", "0.59.0 \n");
      ("crlf", "0.59.0\r\n");
      ("blank second line", "0.59.0\n\n");
      ("two versions", "0.59.0\n0.60.0\n");
      ("v prefix", "v0.59.0\n");
      ("prerelease", "0.59.0-rc1\n");
      ("empty", "");
    ];
  (* Negative: missing or added blob -> Code *)
  assert_equal Release.Code
    (Release.classify_drift ~quest:q ~repo_mode:"host"
       ~blob_pair:(pair_of ~path:"VERSION" None (Some "0.59.0\n"))
       [ "VERSION" ]);
  assert_equal Release.Code
    (Release.classify_drift ~quest:q ~repo_mode:"host"
       ~blob_pair:(pair_of ~path:"VERSION" (Some "0.58.0\n") None)
       [ "VERSION" ]);
  assert_equal Release.Code
    (Release.classify_drift ~quest:q ~repo_mode:"self"
       ~blob_pair:(pair_of ~path:"src/quest/gitx.ml" None (Some gitx_v2))
       [ "src/quest/gitx.ml" ]);
  (* Negative: own quest.json alongside pure bump -> Code *)
  assert_equal Release.Code
    (Release.classify_drift ~quest:q ~repo_mode:"self"
       ~blob_pair:(pair_of ~path:"src/quest/gitx.ml" (Some gitx_v1) (Some gitx_v2))
       [ "docs/quests/2026-12-18-my-q/quest.json"; "src/quest/gitx.ml" ])

(* ---------- QCheck2 properties ---------- *)

let gen_seg =
  QCheck2.Gen.(string_size ~gen:(oneof [ char_range 'a' 'z'; char_range '0' '9'; return '-'; return '.' ]) (int_range 1 10))

let law_non_docs_prefix_never_doc_only =
  QCheck2.Test.make ~count:300 ~name:"law_non_docs_prefix_never_doc_only"
    ~print:Fun.id
    QCheck2.Gen.(map2 (fun a b -> a ^ "/" ^ b)
      (oneof_list [ "src"; "test"; "skills"; "scripts"; "plans"; "completions"; "bin" ])
      gen_seg)
    (fun p -> not (Release.is_doc_only_path ~quest:(Some "q1") p))

let law_dotdot_never_doc_only =
  QCheck2.Test.make ~count:200 ~name:"law_dotdot_never_doc_only"
    ~print:Fun.id
    QCheck2.Gen.(map (fun s -> "docs/icebox/../" ^ s) gen_seg)
    (fun p -> not (Release.is_doc_only_path ~quest:(Some "q1") p))

let law_classify_drift_monotonic =
  QCheck2.Test.make ~count:200 ~name:"law_classify_drift_monotonic"
    ~print:(fun (xs, bad) -> String.concat "," xs ^ " + " ^ bad)
    QCheck2.Gen.(pair
      (list_size (int_range 0 5) (map (fun s -> "docs/icebox/" ^ s ^ ".md")
        (string_size ~gen:(char_range 'a' 'z') (int_range 1 8))))
      (map (fun s -> "src/" ^ s ^ ".ml")
        (string_size ~gen:(char_range 'a' 'z') (int_range 1 8))))
    (fun (docs, code_file) ->
      let no_blobs _ = (None, None) in
      Release.classify_drift ~quest:(Some "q1") ~repo_mode:"self" ~blob_pair:no_blobs docs = Release.Doc_only
      && Release.classify_drift ~quest:(Some "q1") ~repo_mode:"self" ~blob_pair:no_blobs (code_file :: docs) = Release.Code)

let gen_sv =
  QCheck2.Gen.(map3 sv (int_range 0 99) (int_range 0 99) (int_range 0 99))

let law_pure_version_bump_fail_closed =
  let open QCheck2.Gen in
  let ident_gen = string_size ~gen:(char_range 'a' 'z') (int_range 1 8) in
  QCheck2.Test.make ~count:300 ~name:"law_pure_version_bump_fail_closed"
    ~print:(fun (v1, v2, id) ->
      Printf.sprintf "%s -> %s (%s)" (Release.format_semver v1) (Release.format_semver v2) id)
    (triple gen_sv gen_sv ident_gen)
    (fun (v1, v2, id) ->
      let s1 = Release.format_semver v1 and s2 = Release.format_semver v2 in
      let g1 = Printf.sprintf "let header = \"%s\"\nlet bp3_version = \"%s\"\nlet tail = 1\n" id s1 in
      let g2 = Printf.sprintf "let header = \"%s\"\nlet bp3_version = \"%s\"\nlet tail = 1\n" id s2 in
      let g2_trail = Printf.sprintf "let header = \"%s\"\nlet bp3_version = \"%s\"; %s \"x\"\nlet tail = 1\n" id s2 id in
      let g2_pad = Printf.sprintf "let header = \"%s\"\nlet bp3_version = \" %s \"\nlet tail = 1\n" id s2 in
      let g2_code = Printf.sprintf "let header = \"%s_x\"\nlet bp3_version = \"%s\"\nlet tail = 1\n" id s2 in
      let self_ok =
        Release.classify_drift ~quest:(Some "q1") ~repo_mode:"self"
          ~blob_pair:(fun _ -> (Some g1, Some g2)) [ "src/quest/gitx.ml" ] = Release.Doc_only in
      let self_rejects =
        Release.classify_drift ~quest:(Some "q1") ~repo_mode:"self"
          ~blob_pair:(fun _ -> (Some g1, Some g2_trail)) [ "src/quest/gitx.ml" ] = Release.Code
        && Release.classify_drift ~quest:(Some "q1") ~repo_mode:"self"
             ~blob_pair:(fun _ -> (Some g1, Some g2_pad)) [ "src/quest/gitx.ml" ] = Release.Code
        && Release.classify_drift ~quest:(Some "q1") ~repo_mode:"self"
             ~blob_pair:(fun _ -> (Some g1, Some g2_code)) [ "src/quest/gitx.ml" ] = Release.Code
        && Release.classify_drift ~quest:(Some "q1") ~repo_mode:"host"
             ~blob_pair:(fun _ -> (Some g1, Some g2)) [ "src/quest/gitx.ml" ] = Release.Code in
      let host_ok =
        Release.classify_drift ~quest:(Some "q1") ~repo_mode:"host"
          ~blob_pair:(fun _ -> (Some (s1 ^ "\n"), Some (s2 ^ "\n"))) [ "VERSION" ] = Release.Doc_only in
      let host_rejects =
        Release.classify_drift ~quest:(Some "q1") ~repo_mode:"host"
          ~blob_pair:(fun _ -> (Some (s1 ^ "\n"), Some (" " ^ s2 ^ "\n"))) [ "VERSION" ] = Release.Code
        && Release.classify_drift ~quest:(Some "q1") ~repo_mode:"host"
             ~blob_pair:(fun _ -> (Some (s1 ^ "\n"), Some (s2 ^ "\n" ^ id ^ "\n"))) [ "VERSION" ] = Release.Code
        && Release.classify_drift ~quest:(Some "q1") ~repo_mode:"self"
             ~blob_pair:(fun _ -> (Some (s1 ^ "\n"), Some (s2 ^ "\n"))) [ "VERSION" ] = Release.Code in
      self_ok && self_rejects && host_ok && host_rejects)

let gen_active_bump =
  QCheck2.Gen.oneof_list [ Release.Major; Release.Minor; Release.Patch ]

let law_semver_tag_roundtrip =
  QCheck2.Test.make ~count:300 ~name:"law_semver_tag_roundtrip"
    ~print:Release.format_tag gen_sv
    (fun v -> Release.parse_semver_tag (Release.format_tag v) = Some v)

let law_next_semver_is_strictly_greater_and_obeys_reset_laws =
  QCheck2.Test.make ~count:500 ~name:"law_next_semver_is_strictly_greater_and_obeys_reset_laws"
    ~print:(fun (v, b) -> Release.format_semver v ^ " + " ^ Release.bump_to_string b)
    QCheck2.Gen.(pair gen_sv gen_active_bump)
    (fun (v, b) ->
      match Release.next_semver (Some v) b with
      | None -> false
      | Some n ->
          Release.compare_semver n v > 0
          && (match b with
              | Release.Major -> n.major = v.major + 1 && n.minor = 0 && n.patch = 0
              | Release.Minor -> n.major = v.major && n.minor = v.minor + 1 && n.patch = 0
              | Release.Patch -> n.major = v.major && n.minor = v.minor && n.patch = v.patch + 1
              | Release.None_bump -> false))

let case_classify_desk_cleanup_covers_all_states _ =
  assert_equal Release.Release_desk (Release.classify_desk_cleanup Release.Desk_missing);
  assert_equal Release.Release_desk (Release.classify_desk_cleanup Release.Desk_clean);
  assert_equal
    (Release.Keep_desk { reason = "dirty"; warning = "W_DESK_DIRTY_KEPT" })
    (Release.classify_desk_cleanup Release.Desk_dirty);
  assert_equal
    (Release.Keep_desk { reason = "cleanup_failed"; warning = "W_DESK_CLEANUP_FAILED" })
    (Release.classify_desk_cleanup Release.Desk_corrupt)

let case_max_bump_and_render_map_what_changed _ =
  assert_equal Release.Minor (Release.max_bump []);
  assert_equal Release.Patch (Release.max_bump ~default:Release.Patch []);
  assert_equal Release.None_bump (Release.max_bump [ Release.None_bump ]);
  assert_equal Release.Patch (Release.max_bump [ Release.None_bump; Release.Patch ]);
  assert_equal Release.Minor (Release.max_bump [ Release.Patch; Release.Minor; Release.None_bump ]);
  assert_equal Release.Major (Release.max_bump [ Release.Patch; Release.Major; Release.Minor ]);
  let notes =
    Release.render_map_what_changed
      ~map_id:"demo-map" ~map_title:"Demo Map" ~map_tldr:"Wave rollup."
      ~map_path:"docs/maps/demo-map/map.json"
      ~tag:"v0.4.0" ~prev_tag:(Some "v0.3.0")
      ~promoted:[
        { Release.mq_slug = "q1"; mq_label = Some "1.0"; mq_summary = "First quest" };
        { Release.mq_slug = "q2"; mq_label = None; mq_summary = "Second quest" };
      ]
      ~commit_subjects:[] () in
  assert_equal "v0.4.0 — Demo Map" notes.Release.title;
  assert_bool "has q1 bullet" (contains_sub notes.Release.body "- `q1` (1.0): First quest");
  assert_bool "has q2 bullet" (contains_sub notes.Release.body "- `q2`: Second quest");
  assert_bool "no partial note" (not (contains_sub notes.Release.body "Scope: partial"));
  assert_bool "has map path" (contains_sub notes.Release.body "Map: `docs/maps/demo-map/map.json`")

let gen_any_bump =
  QCheck2.Gen.oneof_list [ Release.Major; Release.Minor; Release.Patch; Release.None_bump ]

let law_max_bump_monotonic_and_commutative =
  QCheck2.Test.make ~count:500 ~name:"law_max_bump_monotonic_and_commutative"
    ~print:(fun (xs, extra) ->
      String.concat "," (List.map Release.bump_to_string xs) ^ " + " ^ Release.bump_to_string extra)
    QCheck2.Gen.(pair (list_size (int_range 1 8) gen_any_bump) gen_any_bump)
    (fun (xs, extra) ->
      let m = Release.max_bump xs in
      let rev_m = Release.max_bump (List.rev xs) in
      let m_ext = Release.max_bump (extra :: xs) in
      let m_app = Release.max_bump (xs @ [ extra ]) in
      m = rev_m
      && m_ext = m_app
      && Release.bump_rank m_ext >= Release.bump_rank m
      && Release.bump_rank m_ext >= Release.bump_rank extra
      && List.for_all (fun b -> Release.bump_rank m >= Release.bump_rank b) xs)

let case_resolve_bump_pre_prod_soft_clamp _ =
  (* Alpha/Beta declared Major without explicit override clamps to Minor + W_PRE_PROD_MAJOR_CLAMPED *)
  List.iter (fun lc ->
    let (eff, warn) =
      Release.resolve_bump ~lifecycle:(Some (lc, Quest_spec.Repo_src))
        ~declared_bump:Release.Major ~explicit_bump:None in
    assert_equal Release.Minor eff;
    (match warn with
     | Some cw ->
         assert_equal Names.w_pre_prod_major_clamped cw.cw_code;
         assert_equal Release.Major cw.cw_declared_bump;
         assert_equal Release.Minor cw.cw_effective_bump;
         assert_equal lc cw.cw_lifecycle;
         let j = Release.clamp_warning_to_json cw in
         assert_equal (`String Names.w_pre_prod_major_clamped) (Yojson.Safe.Util.member "code" j)
     | None -> assert_failure "expected clamp warning for pre-prod major"))
    [ Backpack.Alpha; Backpack.Beta ];
  (* Explicit --bump major always overrides clamp *)
  let (eff_exp, w_exp) =
    Release.resolve_bump ~lifecycle:(Some (Backpack.Beta, Quest_spec.Repo_src))
      ~declared_bump:Release.Major ~explicit_bump:(Some Release.Major) in
  assert_equal Release.Major eff_exp;
  assert_equal None w_exp;
  (* Prod declared Major passes through with 0 warnings *)
  let (eff_prod, w_prod) =
    Release.resolve_bump ~lifecycle:(Some (Backpack.Prod, Quest_spec.Repo_src))
      ~declared_bump:Release.Major ~explicit_bump:None in
  assert_equal Release.Major eff_prod;
  assert_equal None w_prod;
  (* Unresolved lifecycle (None) never invents a silent default clamp *)
  let (eff_none, w_none) =
    Release.resolve_bump ~lifecycle:None ~declared_bump:Release.Major ~explicit_bump:None in
  assert_equal Release.Major eff_none;
  assert_equal None w_none

let law_resolve_bump_matrix =
  let open QCheck2.Gen in
  let gen_lc = option (pair (oneof_list [ Backpack.Alpha; Backpack.Beta; Backpack.Prod ])
                         (oneof_list [ Quest_spec.Quest_src; Quest_spec.Map_src; Quest_spec.Repo_src ])) in
  QCheck2.Test.make ~count:400 ~name:"law_resolve_bump_matrix"
    (triple gen_lc gen_any_bump (option gen_any_bump))
    (fun (lifecycle, declared_bump, explicit_bump) ->
      let (eff, warn) = Release.resolve_bump ~lifecycle ~declared_bump ~explicit_bump in
      match explicit_bump with
      | Some b -> eff = b && warn = None
      | None ->
          (match lifecycle, declared_bump with
           | Some ((Backpack.Alpha | Backpack.Beta), _), Release.Major ->
               eff = Release.Minor && warn <> None
           | _ -> eff = declared_bump && warn = None))

let case_render_what_changed_for_quest_json_and_doc_only_json _ =
  let meta = {
    Release.status = Some "active";
    bump = Some "minor";
    lifecycle = Some "alpha";
    title = "JSON Quest Title";
    tldr = "JSON-first release summary.";
    closes_tickets = Ok [];
  } in
  let notes =
    Release.render_what_changed_for
      ~quest_path:"docs/quests/demo-json/quest.json"
      ~quest:"demo-json" ~tag:"v0.3.0" ~prev_tag:(Some "v0.2.0")
      ~meta ~nodes:[] ~commit_subjects:[ "feat: json quest" ] () in
  assert_equal "v0.3.0 — JSON Quest Title" notes.Release.title;
  assert_bool "cites quest.json" (contains_sub notes.Release.body "Quest: `docs/quests/demo-json/quest.json`");
  assert_bool "includes tldr" (contains_sub notes.Release.body "JSON-first release summary.");
  assert_bool "docs/icebox/*.json is doc_only"
    (Release.is_doc_only_path ~quest:(Some "q1") "docs/icebox/2026-12-02-idea.json");
  assert_bool "other quest.json is doc_only"
    (Release.is_doc_only_path ~quest:(Some "q1") "docs/quests/q2/quest.json");
  assert_bool "same quest.json is NOT doc_only"
    (not (Release.is_doc_only_path ~quest:(Some "q1") "docs/quests/q1/quest.json"));
  let parsed = Release.parse_quest_json
      {|{"version":1,"quest":"q-nobump","status":"active","title":"No Bump","tldr":"Summary kept even without bump."}|} in
  assert_equal (Some "active") parsed.Release.status;
  assert_equal None parsed.Release.bump;
  assert_equal "No Bump" parsed.Release.title;
  assert_equal "Summary kept even without bump." parsed.Release.tldr;
  assert_equal (Ok []) parsed.Release.closes_tickets;
  let with_tix = Release.parse_quest_json
      {|{"version":1,"quest":"q-tix","title":"T","tldr":"x","closes_tickets":[69,70]}|} in
  assert_equal (Ok [ 69; 70 ]) with_tix.Release.closes_tickets;
  let bad_tix = Release.parse_quest_json
      {|{"version":1,"quest":"q-tix","title":"T","tldr":"x","closes_tickets":[0,69,69]}|} in
  assert_bool "malformed closes_tickets returns Error" (Result.is_error bad_tix.Release.closes_tickets);
  let bad = Release.parse_quest_json "{invalid" in
  assert_equal Release.empty_quest_meta bad

(* ---------- preview_digest & chat-LGTM owner consent verification (#122) ---------- *)

let sample_scope = {
  Release.ps_repo = "bp3";
  ps_mode = "quest";
  ps_target_id = "2026-12-18-owner-approvals";
  ps_source_sha = "1111111111111111111111111111111111111111";
  ps_target_branch = "master";
  ps_target_base_sha = "2222222222222222222222222222222222222222";
  ps_tag = Some "v0.54.0";
  ps_no_gh = false;
  ps_no_deploy = false;
  ps_remote = "origin";
  ps_skip_verify = false;
  ps_ticket_id = None;
}

let case_preview_digest_changes_on_any_scope_drift _ =
  let base = Release.preview_digest_of_scope sample_scope in
  assert_equal ~printer:string_of_int 32 (String.length base);
  assert_equal ~printer:Fun.id base (Release.preview_digest_of_scope sample_scope);
  let mutations = [
    ("repo", { sample_scope with ps_repo = "other" });
    ("mode", { sample_scope with ps_mode = "map" });
    ("target_id", { sample_scope with ps_target_id = "2026-12-18-other" });
    ("source_sha", { sample_scope with ps_source_sha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" });
    ("target_branch", { sample_scope with ps_target_branch = "main" });
    ("target_base_sha", { sample_scope with ps_target_base_sha = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" });
    ("tag_changed", { sample_scope with ps_tag = Some "v0.55.0" });
    ("tag_none", { sample_scope with ps_tag = None });
    ("no_gh", { sample_scope with ps_no_gh = true });
    ("no_deploy", { sample_scope with ps_no_deploy = true });
    ("remote", { sample_scope with ps_remote = "upstream" });
    ("skip_verify", { sample_scope with ps_skip_verify = true });
    ("ticket_id", { sample_scope with ps_ticket_id = Some 174 });
  ] in
  List.iter (fun (label, mutated) ->
    let d = Release.preview_digest_of_scope mutated in
    assert_bool ("digest must change on " ^ label) (d <> base))
    mutations

let law_preview_digest_distinguishes_publish_and_sha_toggles =
  let open QCheck2.Gen in
  let sha_gen =
    string_size ~gen:(oneof_list [ '0'; '1'; '2'; '3'; 'a'; 'b'; 'c'; 'd'; 'e'; 'f' ]) (return 40) in
  let tag_gen = option (map (fun n -> Printf.sprintf "v0.%d.0" n) (int_range 1 99)) in
  QCheck2.Test.make ~count:250 ~name:"law_preview_digest_distinguishes_publish_and_sha_toggles"
    (quad sha_gen sha_gen tag_gen (pair bool bool))
    (fun (src_sha, base_sha, tag, (no_gh, no_deploy)) ->
      let s = { sample_scope with
                ps_source_sha = src_sha; ps_target_base_sha = base_sha;
                ps_tag = tag; ps_no_gh = no_gh; ps_no_deploy = no_deploy } in
      let d0 = Release.preview_digest_of_scope s in
      let d_gh = Release.preview_digest_of_scope { s with ps_no_gh = not no_gh } in
      let d_dep = Release.preview_digest_of_scope { s with ps_no_deploy = not no_deploy } in
      let alt_tag = match tag with Some _ -> None | None -> Some "v0.0.1" in
      let d_tag = Release.preview_digest_of_scope { s with ps_tag = alt_tag } in
      String.length d0 = 32 && d0 <> d_gh && d0 <> d_dep && d0 <> d_tag)

let mk_turn ?(source = "user_input") ?(ts = 1797600100.0) said = {
  Tx.ht_step = 10;
  ht_ts = ts;
  ht_iso = "2026-12-18T12:01:40Z";
  ht_source = source;
  ht_agent_asked = "Ready to release?";
  ht_human_said = said;
  ht_nearby_edges = [];
}

let case_verify_release_consent_turn_matrix _ =
  let digest = Release.preview_digest_of_scope sample_scope in
  let valid_prev =
    Printf.sprintf
      "Ran bp3 release %s --dry-run: ready_to_release=true tag=v0.54.0 preview_digest=%s"
      sample_scope.ps_target_id digest in
  let src_ts = Some 1797600000.0 in
  (* Accepted explicit owner LGTMs *)
  List.iter (fun ok_msg ->
    match Release.verify_release_consent_turn
            ~target_id:sample_scope.ps_target_id ~tag:sample_scope.ps_tag
            ~preview_digest:digest ~source_commit_ts:src_ts
            ~preceding_text:valid_prev (mk_turn ok_msg) with
    | Ok quote -> assert_equal ~printer:Fun.id (String.trim ok_msg) quote
    | Error reason -> assert_failure ("expected Ok for " ^ ok_msg ^ ", got Error " ^ reason))
    [ "LGTM"; "lgtm, ship it!"; "yes, release v0.54.0"; "release v0.54.0"; "go ahead and promote"; "yep"; "ok" ];
  (* ask_question owner turn also accepted *)
  (match Release.verify_release_consent_turn
           ~target_id:sample_scope.ps_target_id ~tag:sample_scope.ps_tag
           ~preview_digest:digest ~source_commit_ts:src_ts
           ~preceding_text:valid_prev (mk_turn ~source:"ask_question" "LGTM") with
   | Ok "LGTM" -> ()
   | _ -> assert_failure "expected ask_question owner LGTM to succeed");
  (* Non-owner source rejected *)
  (match Release.verify_release_consent_turn
           ~target_id:sample_scope.ps_target_id ~tag:sample_scope.ps_tag
           ~preview_digest:digest ~source_commit_ts:src_ts
           ~preceding_text:valid_prev (mk_turn ~source:"assistant" "LGTM") with
   | Error "not_owner_turn" -> ()
   | _ -> assert_failure "expected non-owner source rejection");
  (* Pre-commit LGTM rejected *)
  (match Release.verify_release_consent_turn
           ~target_id:sample_scope.ps_target_id ~tag:sample_scope.ps_tag
           ~preview_digest:digest ~source_commit_ts:src_ts
           ~preceding_text:valid_prev (mk_turn ~ts:1797599999.0 "LGTM") with
   | Error "predates_source_commit" -> ()
   | _ -> assert_failure "expected pre-commit LGTM rejection");
  (* Missing/wrong preceding preview (e.g. earlier Red Ink LGTM) rejected *)
  List.iter (fun bad_prev ->
    match Release.verify_release_consent_turn
            ~target_id:sample_scope.ps_target_id ~tag:sample_scope.ps_tag
            ~preview_digest:digest ~source_commit_ts:src_ts
            ~preceding_text:bad_prev (mk_turn "LGTM") with
    | Error "missing_release_preview" -> ()
    | _ -> assert_failure ("expected missing_release_preview for: " ^ bad_prev))
    [
      "Red Ink Slice 1: shape looks clean, ready to advance?";
      "bp3 release other-quest --dry-run tag=v0.54.0 preview_digest=" ^ digest;
      "bp3 release " ^ sample_scope.ps_target_id ^ " --dry-run tag=v0.99.0 preview_digest=" ^ digest;
      "bp3 release " ^ sample_scope.ps_target_id ^ " --dry-run tag=v0.54.0 preview_digest=00000000000000000000000000000000";
    ];
  (* Quoted, negated, deferred, question, node-approval-only, and non-consent turns rejected with exact tags *)
  List.iter (fun (msg, want_err, label) ->
    match Release.verify_release_consent_turn
            ~target_id:sample_scope.ps_target_id ~tag:sample_scope.ps_tag
            ~preview_digest:digest ~source_commit_ts:src_ts
            ~preceding_text:valid_prev (mk_turn msg) with
    | Error got ->
        assert_equal ~msg:("wrong error tag for " ^ label ^ ": " ^ msg) ~printer:Fun.id want_err got
    | Ok _ -> assert_failure ("expected rejection for " ^ label ^ ": " ^ msg))
    [
      ("\"LGTM\"", "quoted_or_non_consent", "double-quoted");
      ("'lgtm'", "quoted_or_non_consent", "single-quoted");
      ("`lgtm`", "quoted_or_non_consent", "backtick-quoted");
      ("\xe2\x80\x9cLGTM\xe2\x80\x9d", "quoted_or_non_consent", "smart double-quoted");
      ("\xe2\x80\x98lgtm\xe2\x80\x99", "quoted_or_non_consent", "smart single-quoted");
      ("> LGTM", "quoted_or_non_consent", "blockquoted");
      ("He said \"LGTM\" earlier", "missing_release_consent", "embedded quoted lgtm");
      ("don't release yet", "negated_or_deferred", "negated don't");
      ("don\xe2\x80\x99t ship it", "negated_or_deferred", "smart apostrophe don't");
      ("LGTM if tests pass", "negated_or_deferred", "conditional if");
      ("ship it when ready", "negated_or_deferred", "conditional when");
      ("do not ship this", "negated_or_deferred", "negated do not");
      ("not lgtm, fix tests first", "negated_or_deferred", "negated not lgtm");
      ("not ok to release", "negated_or_deferred", "negated not ok");
      ("should not release", "negated_or_deferred", "negated should not");
      ("never release this", "negated_or_deferred", "negated never");
      ("not good to go", "negated_or_deferred", "negated not good to go");
      ("cannot release yet", "negated_or_deferred", "negated cannot");
      ("can't ship this", "negated_or_deferred", "negated can't");
      ("please fix the release notes first", "negated_or_deferred", "fix release notes");
      ("hold the release", "negated_or_deferred", "hold release");
      ("yes, fix tests", "negated_or_deferred", "yes fix tests");
      ("lgtm, but change the version", "negated_or_deferred", "conditional caveat");
      ("wait, hold off", "negated_or_deferred", "deferred wait");
      ("lgtm?", "negated_or_deferred", "question");
      ("no, let's check", "negated_or_deferred", "refusal no");
      ("approve node-ca-1 human-actor", "node_approval_only", "node approval");
      ("lgtm on red-ink slice 2", "node_approval_only", "red-ink slice");
      ("bp3 q approve looks fine", "node_approval_only", "bp3 q approve");
      ("ok let me review the diff first", "negated_or_deferred", "non-consent review");
      ("the release notes are long", "missing_release_consent", "bare release noun");
      ("yes, let me think", "missing_release_consent", "non-consent yes");
      ("thanks for the summary", "missing_release_consent", "non-consent thanks");
    ]

let case_render_breaking_changes_section_quest_and_map _ =
  let dummy_cw = {
    Release.cw_code = Names.w_pre_prod_major_clamped;
    cw_declared_bump = Release.Major;
    cw_effective_bump = Release.Minor;
    cw_lifecycle = Backpack.Alpha;
    cw_lifecycle_source = Quest_spec.Repo_src;
    cw_message = "clamped";
  } in
  assert_equal (true, true)
    (Release.breaking_flags ~declared_bump:Release.Major ~bump:Release.Minor ~clamp_warn:(Some dummy_cw));
  assert_equal (true, false)
    (Release.breaking_flags ~declared_bump:Release.Major ~bump:Release.Major ~clamp_warn:None);
  assert_equal (true, false)
    (Release.breaking_flags ~declared_bump:Release.Minor ~bump:Release.Major ~clamp_warn:None);
  assert_equal (false, false)
    (Release.breaking_flags ~declared_bump:Release.Minor ~bump:Release.Minor ~clamp_warn:None);
  assert_equal (false, false)
    (Release.breaking_flags ~declared_bump:Release.Patch ~bump:Release.Patch ~clamp_warn:None);
  let nodes = [
    { Release.node_id = "n1"; state = "landed";
      commit = Some "abcdef1234567890"; subject = "feat!: drop old verb" };
  ] in
  let promoted = [
    { Release.mq_slug = "q-break"; mq_label = Some "1.0"; mq_summary = "Remove old verb" };
  ] in
  let want_clamped =
    "## Breaking changes\n- This release includes breaking changes (declared major bump, clamped to minor under pre-prod lifecycle).\n\n## What changed\n" in
  let want_unclamped =
    "## Breaking changes\n- This release includes breaking changes (major bump).\n\n## What changed\n" in
  (* Default / breaking=false omits ## Breaking changes even if clamped=true *)
  let q_def =
    Release.render_what_changed ~quest:"q-minor" ~tag:"v0.2.0" ~prev_tag:(Some "v0.1.0")
      ~meta:sample_meta ~nodes ~commit_subjects:[] () in
  assert_bool "quest default omits Breaking changes" (not (contains_sub q_def.Release.body "## Breaking changes"));
  let q_false_clamped =
    Release.render_what_changed_for ~breaking:false ~clamped:true
      ~quest_path:"docs/quests/q-minor/quest.json"
      ~quest:"q-minor" ~tag:"v0.2.0" ~prev_tag:(Some "v0.1.0")
      ~meta:sample_meta ~nodes ~commit_subjects:[] () in
  assert_bool "quest breaking=false clamped=true omits Breaking changes"
    (not (contains_sub q_false_clamped.Release.body "## Breaking changes"));
  let m_def =
    Release.render_map_what_changed ~map_id:"m1" ~map_title:"M1" ~map_tldr:"tldr"
      ~map_path:"docs/maps/m1/map.json" ~tag:"v0.2.0" ~prev_tag:(Some "v0.1.0")
      ~promoted ~commit_subjects:[] () in
  assert_bool "map default omits Breaking changes" (not (contains_sub m_def.Release.body "## Breaking changes"));
  (* breaking=true, clamped=true -> right before ## What changed with pre-prod clamp wording *)
  let q_clamped =
    Release.render_what_changed ~breaking:true ~clamped:true
      ~quest:"q-break" ~tag:"v0.2.0" ~prev_tag:(Some "v0.1.0")
      ~meta:sample_meta ~nodes ~commit_subjects:[] () in
  assert_bool "quest breaking+clamped block right before What changed"
    (contains_sub q_clamped.Release.body want_clamped);
  let m_clamped =
    Release.render_map_what_changed ~breaking:true ~clamped:true
      ~map_id:"m1" ~map_title:"M1" ~map_tldr:"tldr"
      ~map_path:"docs/maps/m1/map.json" ~tag:"v0.2.0" ~prev_tag:(Some "v0.1.0")
      ~promoted ~commit_subjects:[] () in
  assert_bool "map breaking+clamped block right before What changed"
    (contains_sub m_clamped.Release.body want_clamped);
  (* breaking=true, clamped=false -> right before ## What changed without clamp wording *)
  let q_major =
    Release.render_what_changed_for ~breaking:true ~clamped:false
      ~quest_path:"docs/quests/q-break/quest.json"
      ~quest:"q-break" ~tag:"v1.0.0" ~prev_tag:(Some "v0.1.0")
      ~meta:sample_meta ~nodes ~commit_subjects:[] () in
  assert_bool "quest breaking unclamped block right before What changed"
    (contains_sub q_major.Release.body want_unclamped);
  assert_bool "quest unclamped omits pre-prod clamp text"
    (not (contains_sub q_major.Release.body "clamped to minor"));
  let m_major =
    Release.render_map_what_changed ~breaking:true ~clamped:false
      ~map_id:"m1" ~map_title:"M1" ~map_tldr:"tldr"
      ~map_path:"docs/maps/m1/map.json" ~tag:"v1.0.0" ~prev_tag:(Some "v0.1.0")
      ~promoted ~commit_subjects:[] () in
  assert_bool "map breaking unclamped block right before What changed"
    (contains_sub m_major.Release.body want_unclamped)

let case_progress_flag_and_select_heartbeats _ =
  (* 1. --progress parsing, duplicate rejection, and help/mk_progress gating *)
  (match Release_io.parse_args [ "q1"; "--progress" ] with
   | Ok o ->
       assert_bool "progress enabled" o.progress;
       assert_equal (Some "q1") o.quest
   | Error e -> assert_failure ("unexpected parse error: " ^ e.ce_guidance));
  (match Release_io.parse_args [ "q1" ] with
   | Ok o -> assert_bool "progress default false" (not o.progress)
   | Error e -> assert_failure ("unexpected parse error: " ^ e.ce_guidance));
  (match Release_io.parse_args [ "q1"; "--progress"; "--progress" ] with
   | Error e ->
       assert_equal Names.e_usage e.ce_code;
       assert_bool "mentions duplicate --progress" (contains_sub e.ce_guidance "--progress")
   | Ok _ -> assert_failure "expected duplicate --progress error");
  assert_bool "help mentions --progress" (contains_sub Release_io.help_release "--progress");
  assert_bool "help includes Pi example" (contains_sub Release_io.help_release "Pi example:");
  (* mk_progress disables heartbeat on --dry-run even when force=true *)
  let p_dry = Release_io.mk_progress ~dry_run:true ~force:true ~heartbeat_s:1.0 () in
  assert_equal None p_dry.pr_heartbeat_s;
  let p_on = Release_io.mk_progress ~dry_run:false ~force:true ~heartbeat_s:1.5 () in
  assert_equal (Some 1.5) p_on.pr_heartbeat_s;
  let p_no_hb = Release_io.mk_progress ~dry_run:false ~force:true () in
  assert_equal None p_no_hb.pr_heartbeat_s;
  (* 2. run_argv_select emits heartbeats while timeout_s=None and stops on exit *)
  let ticks = ref [] in
  (match
     Gitx.run_argv_select
       ~stderr_mode:`Merge
       ~cap_mode:`Unbounded
       ~heartbeat:(0.06, fun elapsed -> ticks := elapsed :: !ticks)
       [ "sh"; "-c"; "sleep 0.22; echo done-ok" ]
   with
   | `Ok (0, out, _) ->
       assert_equal "done-ok" (String.trim out);
       assert_bool "at least 2 heartbeats fired before exit" (List.length !ticks >= 2);
       let ordered = List.rev !ticks in
       assert_bool "elapsed times positive" (List.for_all (fun e -> e > 0.0) ordered)
   | _ -> assert_failure "expected `Ok 0 from run_argv_select");
  let count_after_ok = List.length !ticks in
  Unix.sleepf 0.1;
  assert_equal ~msg:"zero post-exit heartbeats after success" count_after_ok (List.length !ticks);
  (* 3. run_argv_select emits heartbeats and stops cleanly on failure *)
  let fail_ticks = ref [] in
  (match
     Gitx.run_argv_select
       ~stderr_mode:`Merge
       ~cap_mode:`Unbounded
       ~heartbeat:(0.06, fun elapsed -> fail_ticks := elapsed :: !fail_ticks)
       [ "sh"; "-c"; "sleep 0.16; echo boom >&2; exit 7" ]
   with
   | `Ok (7, out, _) ->
       assert_equal "boom" (String.trim out);
       assert_bool "heartbeat fired before failure exit" (List.length !fail_ticks >= 1)
   | _ -> assert_failure "expected `Ok 7 from failing child");
  let count_after_fail = List.length !fail_ticks in
  Unix.sleepf 0.1;
  assert_equal ~msg:"zero post-exit heartbeats after failure" count_after_fail (List.length !fail_ticks);
  (* 4. Child closing stdout early before exiting still ticks inside wait_until_exit *)
  let eof_ticks = ref [] in
  (match
     Gitx.run_argv_select
       ~stderr_mode:`Merge
       ~cap_mode:`Unbounded
       ~heartbeat:(0.05, fun elapsed -> eof_ticks := elapsed :: !eof_ticks)
       [ "sh"; "-c"; "exec >/dev/null 2>&1; sleep 0.15" ]
   with
   | `Ok (0, "", _) ->
       assert_bool "wait_until_exit fired heartbeat after pipe EOF" (List.length !eof_ticks >= 1)
   | _ -> assert_failure "expected `Ok 0 after early EOF")

let case_skip_verify_flag_and_notes _ =
  (* --skip-verify requires non-empty --reason and rejects duplicates / --publish-only *)
  (match Release_io.parse_args [ "q1"; "--skip-verify" ] with
   | Error e ->
       assert_equal Names.e_usage e.ce_code;
       assert_bool "mentions --reason" (contains_sub e.ce_guidance "--reason")
   | Ok _ -> assert_failure "expected --skip-verify without --reason to fail");
  (match Release_io.parse_args [ "q1"; "--skip-verify"; "--reason"; "   " ] with
   | Error e -> assert_equal Names.e_usage e.ce_code
   | Ok _ -> assert_failure "expected blank --reason to fail");
  (match Release_io.parse_args [ "q1"; "--skip-verify"; "--publish-only"; "--reason"; "x" ] with
   | Error e -> assert_equal Names.e_usage e.ce_code
   | Ok _ -> assert_failure "expected --skip-verify + --publish-only to fail");
  (match Release_io.parse_args [ "q1"; "--skip-verify"; "--skip-verify"; "--reason"; "x" ] with
   | Error e -> assert_equal Names.e_usage e.ce_code
   | Ok _ -> assert_failure "expected duplicate --skip-verify to fail");
  (match Release_io.parse_args [ "q1"; "--skip-verify"; "--reason"; "host load 171 timeout"; "--dry-run" ] with
   | Ok o ->
       assert_bool "skip_verify enabled" o.skip_verify;
       assert_bool "dry_run enabled" o.dry_run;
       assert_equal (Some "host load 171 timeout") o.reason
   | Error e -> assert_failure ("unexpected parse error: " ^ e.ce_guidance));
  assert_bool "help mentions --skip-verify" (contains_sub Release_io.help_release "--skip-verify");
  let base_notes = { Release.tag = "v0.66.0"; title = "v0.66.0"; body = "# v0.66.0\n" } in
  let ov = Release.append_skip_verify_note ~reason:"host load 171" base_notes in
  assert_bool "appends override heading" (contains_sub ov.Release.body "## Verification override");
  assert_bool "appends override reason" (contains_sub ov.Release.body "host load 171")

let case_parse_batched_git_show_and_ident _ =
  assert_equal ("feat: ship", "Line 1\nLine 2")
    (Release_io.parse_subject_and_body "feat: ship\000Line 1\nLine 2\n");
  assert_equal ("only subject", "")
    (Release_io.parse_subject_and_body "only subject\000");
  assert_equal ("no nul", "")
    (Release_io.parse_subject_and_body "no nul\n");
  assert_equal ("Alice Smith", "alice@example.com")
    (Release_io.parse_git_ident_regexp "user.name Old\nuser.email alice@example.com\nuser.name Alice Smith\n");
  assert_equal ("bp3", "bp3@local")
    (Release_io.parse_git_ident_regexp "")

let case_auto_land_judge_paths_and_trailers _ =
  assert_equal ~printer:Fun.id "E_AUTO_LAND_INELIGIBLE" Names.e_auto_land_ineligible;
  (* parse_quest_auto_land *)
  assert_equal (Some true) (Release.parse_quest_auto_land {|{"version":1,"auto_land":true}|});
  assert_equal (Some false) (Release.parse_quest_auto_land {|{"version":1,"auto_land":false}|});
  assert_equal None (Release.parse_quest_auto_land {|{"version":1}|});
  assert_equal None (Release.parse_quest_auto_land {|{"auto_land":"yes"}|});
  assert_equal None (Release.parse_quest_auto_land "{broken");
  (* is_auto_land_blocked_path *)
  let blocked_common = [
    "backpack.json"; "Makefile"; "test/suites.tsv";
    "scripts/receipt"; "scripts/red-first"; "scripts/run-suites";
    "scripts/install-bp3.sh"; "scripts/shell-files";
    "plans/default.yaml"; "scripts/check-gates"; "scripts/release-publish";
    ".github/workflows/ci.yml"; "../escape"; ""; "/abs/path";
  ] in
  List.iter (fun p ->
    assert_bool ("quest blocks " ^ p) (Release.is_auto_land_blocked_path ~mode:Release.Quest_mode p);
    assert_bool ("commit blocks " ^ p) (Release.is_auto_land_blocked_path ~mode:Release.Commit_mode p))
    blocked_common;
  assert_bool "commit blocks docs/quests/*/quest.json"
    (Release.is_auto_land_blocked_path ~mode:Release.Commit_mode "docs/quests/q1/quest.json");
  assert_bool "quest allows docs/quests/*/quest.json"
    (not (Release.is_auto_land_blocked_path ~mode:Release.Quest_mode "docs/quests/q1/quest.json"));
  assert_bool "normal src file allowed"
    (not (Release.is_auto_land_blocked_path ~mode:Release.Commit_mode "src/quest/release.ml"));
  (* evaluate_auto_land *)
  let eval ?(policy_auto_land = None) ?(lifecycle = Some Backpack.Alpha)
      ?(mode = Release.Commit_mode) ?(declared_bump = Release.Patch)
      ?(effective_bump = Release.Patch) ?(work_item_opted_in = true)
      ?(changed_paths = [ "src/cli/bp3_cli.ml"; "test/unit/test_main.ml" ])
      ?(context_protected_changed = false) ?(quest_header_changed = false)
      ?(has_high_blast_node = false) ?(worktree_blockers = [])
      ?(beta_deploy_requires_human = false) ?(gate_cmd_present = true) () =
    Release.evaluate_auto_land ~policy_auto_land ~lifecycle ~mode
      ~declared_bump ~effective_bump ~work_item_opted_in ~changed_paths
      ~context_protected_changed ~quest_header_changed ~has_high_blast_node
      ~worktree_blockers ~beta_deploy_requires_human ~gate_cmd_present in
  let ok_commit = eval () in
  assert_bool "eligible alpha commit" ok_commit.al_eligible;
  assert_equal [] ok_commit.al_reasons;
  let ok_quest =
    eval ~lifecycle:(Some Backpack.Beta) ~mode:Release.Quest_mode
      ~declared_bump:Release.Minor ~effective_bump:Release.Minor
      ~gate_cmd_present:false () in
  assert_bool "eligible beta minor quest" ok_quest.al_eligible;
  assert_equal [] ok_quest.al_reasons;
  let assert_ineligible label want r =
    assert_bool (label ^ " must be ineligible") (not r.Release.al_eligible);
    assert_bool (label ^ " missing reason " ^ want) (List.mem want r.al_reasons) in
  assert_ineligible "prod" "lifecycle_prod_forbidden" (eval ~lifecycle:(Some Backpack.Prod) ());
  assert_ineligible "missing lifecycle" "lifecycle_missing" (eval ~lifecycle:None ());
  assert_ineligible "kill switch" "repo_policy_disabled" (eval ~policy_auto_land:(Some false) ());
  assert_ineligible "not opted in" "work_item_not_opted_in" (eval ~work_item_opted_in:false ());
  assert_ineligible "map mode" "map_mode_forbidden" (eval ~mode:Release.Map_mode ());
  assert_ineligible "alpha clamped major" "major_bump_forbidden"
    (eval ~mode:Release.Quest_mode ~declared_bump:Release.Major ~effective_bump:Release.Minor ());
  assert_ineligible "effective major" "major_bump_forbidden"
    (eval ~mode:Release.Quest_mode ~declared_bump:Release.Minor ~effective_bump:Release.Major ());
  assert_ineligible "commit minor" "commit_mode_patch_only"
    (eval ~declared_bump:Release.Minor ~effective_bump:Release.Minor ());
  assert_ineligible "high blast node" "high_blast_radius_node"
    (eval ~mode:Release.Quest_mode ~has_high_blast_node:true ());
  assert_ineligible "context protected" "protected_context_chapters"
    (eval ~context_protected_changed:true ());
  assert_ineligible "quest header" "quest_header_modified"
    (eval ~mode:Release.Quest_mode ~quest_header_changed:true ());
  assert_ineligible "protected path" "protected_path:Makefile"
    (eval ~changed_paths:[ "Makefile" ] ());
  assert_ineligible "desk blockers" "worktree_blockers_present"
    (eval ~worktree_blockers:[ "dirty desk" ] ());
  assert_ineligible "beta deploy human" "beta_deploy_requires_human"
    (eval ~lifecycle:(Some Backpack.Beta) ~beta_deploy_requires_human:true ());
  assert_ineligible "missing gate" "missing_execution_gate"
    (eval ~gate_cmd_present:false ());
  (* preview_scope JSON omits ticket_id when None, includes when Some *)
  let j_none = Release.preview_scope_to_json sample_scope in
  let j_some = Release.preview_scope_to_json { sample_scope with ps_ticket_id = Some 174 } in
  assert_bool "omits ticket_id key when None"
    (match j_none with `Assoc fs -> not (List.mem_assoc "ticket_id" fs) | _ -> false);
  assert_equal (`Int 174) (Yojson.Safe.Util.member "ticket_id" j_some);
  (* append_approver_trailers & parse_approver_trailer *)
  let base_notes = { Release.tag = "v0.75.2"; title = "v0.75.2"; body = "# v0.75.2\n\nSummary.\n" } in
  let with_tr = Release.append_approver_trailers ~approver:"policy:auto_land" ~ticket_id:174 base_notes in
  assert_bool "contains Ticket trailer" (contains_sub with_tr.body "Ticket: #174");
  assert_equal (Some "policy:auto_land") (Release.parse_approver_trailer with_tr.body);
  assert_equal None (Release.parse_approver_trailer base_notes.body);
  assert_equal (Some "human")
    (Release.parse_approver_trailer "line1\nApprover: old\n\nApprover: human\n")

let case_auto_land_and_ticket_parse_args_matrix _ =
  let assert_ok_args label argv check =
    match Release_io.parse_args argv with
    | Ok opts -> check opts
    | Error e -> assert_failure (label ^ " failed unexpectedly: " ^ e.Gitx.ce_guidance) in
  let assert_usage label argv =
    match Release_io.parse_args argv with
    | Error e ->
        assert_equal ~msg:(label ^ " code") ~printer:Fun.id Names.e_usage e.Gitx.ce_code;
        assert_equal ~msg:(label ^ " exit") ~printer:string_of_int 2 e.Gitx.ce_exit
    | Ok _ -> assert_failure (label ^ " should have been rejected with E_USAGE") in
  assert_ok_args "quest --auto" [ "q1"; "--auto" ] (fun o ->
    assert_equal (Some "q1") o.quest;
    assert_equal true o.auto;
    assert_equal None o.ticket);
  assert_ok_args "commit --ticket --auto" [ "--commit"; "abc1234"; "--ticket"; "174"; "--auto" ] (fun o ->
    assert_equal (Some "abc1234") o.commit;
    assert_equal (Some 174) o.ticket;
    assert_equal true o.auto);
  assert_ok_args "commit --ticket --dry-run" [ "--commit"; "abc1234"; "--ticket"; "174"; "--dry-run" ] (fun o ->
    assert_equal (Some 174) o.ticket;
    assert_equal true o.dry_run;
    assert_equal false o.auto);
  assert_ok_args "commit --ticket manual" [ "--commit"; "abc1234"; "--ticket"; "174" ] (fun o ->
    assert_equal (Some 174) o.ticket;
    assert_equal false o.auto);
  (* Every illegal flag combination -> E_USAGE (exit 2) *)
  assert_usage "--auto + --dry-run" [ "q1"; "--auto"; "--dry-run" ];
  assert_usage "--auto + --map" [ "--map"; "m1"; "--auto" ];
  assert_usage "--auto + --publish-only" [ "q1"; "--auto"; "--publish-only" ];
  assert_usage "--auto + --skip-verify" [ "q1"; "--auto"; "--skip-verify"; "--reason"; "fast" ];
  assert_usage "--auto + --bump major" [ "q1"; "--auto"; "--bump"; "major" ];
  assert_usage "--auto + --ack-*"
    [ "q1"; "--auto"; "--ack-session"; "s1"; "--ack-step"; "2"; "--preview-digest"; "deadbeef" ];
  assert_usage "--commit --auto without --ticket" [ "--commit"; "abc1234"; "--auto" ];
  assert_usage "--ticket with quest" [ "q1"; "--ticket"; "174" ];
  assert_usage "--ticket with --map" [ "--map"; "m1"; "--ticket"; "174" ];
  assert_usage "--ticket with --publish-only" [ "--tag"; "v0.1.0"; "--publish-only"; "--ticket"; "174" ];
  assert_usage "--ticket without --commit" [ "--ticket"; "174" ];
  assert_usage "--ticket 0" [ "--commit"; "abc1234"; "--ticket"; "0" ];
  assert_usage "--ticket non-int" [ "--commit"; "abc1234"; "--ticket"; "abc" ];
  assert_usage "duplicate --auto" [ "q1"; "--auto"; "--auto" ];
  assert_usage "duplicate --ticket" [ "--commit"; "abc1234"; "--ticket"; "1"; "--ticket"; "2" ]

let () =
  run_test_tt_main
    ("release" >::: [
       "case_parse_bump_accepts_four_levels_and_rejects_others" >:: case_parse_bump_accepts_four_levels_and_rejects_others;
       "case_parse_batched_git_show_and_ident" >:: case_parse_batched_git_show_and_ident;
       "case_progress_flag_and_select_heartbeats" >:: case_progress_flag_and_select_heartbeats;
       "case_skip_verify_flag_and_notes" >:: case_skip_verify_flag_and_notes;
       "case_auto_land_judge_paths_and_trailers" >:: case_auto_land_judge_paths_and_trailers;
       "case_auto_land_and_ticket_parse_args_matrix" >:: case_auto_land_and_ticket_parse_args_matrix;
       "case_render_breaking_changes_section_quest_and_map" >:: case_render_breaking_changes_section_quest_and_map;
       "case_parse_semver_tag_is_strict" >:: case_parse_semver_tag_is_strict;
       "case_latest_semver_tag_uses_numeric_order_and_ignores_noise" >:: case_latest_semver_tag_uses_numeric_order_and_ignores_noise;
       "case_next_semver_covers_all_bumps_from_none_and_some" >:: case_next_semver_covers_all_bumps_from_none_and_some;
       "case_parse_github_repo_handles_ssh_https_and_rejects_non_github" >:: case_parse_github_repo_handles_ssh_https_and_rejects_non_github;
       "case_sync_bp3_version_replaces_exact_line_and_fails_closed" >:: case_sync_bp3_version_replaces_exact_line_and_fails_closed;
       "case_render_what_changed_quest_and_commit" >:: case_render_what_changed_quest_and_commit;
       "case_is_doc_only_path_and_classify_drift" >:: case_is_doc_only_path_and_classify_drift;
       "case_pure_version_bump_and_classify_drift" >:: case_pure_version_bump_and_classify_drift;
       "case_classify_desk_cleanup_covers_all_states" >:: case_classify_desk_cleanup_covers_all_states;
       "case_max_bump_and_render_map_what_changed" >:: case_max_bump_and_render_map_what_changed;
       "case_resolve_bump_pre_prod_soft_clamp" >:: case_resolve_bump_pre_prod_soft_clamp;
       "case_render_what_changed_for_quest_json_and_doc_only_json" >:: case_render_what_changed_for_quest_json_and_doc_only_json;
       "case_preview_digest_changes_on_any_scope_drift" >:: case_preview_digest_changes_on_any_scope_drift;
       "case_verify_release_consent_turn_matrix" >:: case_verify_release_consent_turn_matrix;
       QCheck_ounit.to_ounit2_test law_semver_tag_roundtrip;
       QCheck_ounit.to_ounit2_test law_next_semver_is_strictly_greater_and_obeys_reset_laws;
       QCheck_ounit.to_ounit2_test law_non_docs_prefix_never_doc_only;
       QCheck_ounit.to_ounit2_test law_dotdot_never_doc_only;
       QCheck_ounit.to_ounit2_test law_classify_drift_monotonic;
       QCheck_ounit.to_ounit2_test law_pure_version_bump_fail_closed;
       QCheck_ounit.to_ounit2_test law_max_bump_monotonic_and_commutative;
       QCheck_ounit.to_ounit2_test law_resolve_bump_matrix;
       QCheck_ounit.to_ounit2_test law_preview_digest_distinguishes_publish_and_sha_toggles;
     ])
