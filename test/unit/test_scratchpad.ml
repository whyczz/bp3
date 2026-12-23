(* Unit & QCheck2 tests for Scratchpad & Scratchpad_io
   (2026-11-30-quest-scratchpad core.1, Ticket #13). *)
open OUnit2

let mk ?(id = "sp-1") ?(ts = "2026-12-01T00:00:00Z") ?(node = "") ?(author = "agy:s1")
    ?(kind = Scratchpad.Fact) ?key ?(refs = []) ?(active = true) ?resolved_at ?resolution ?resolves_id body =
  { Scratchpad.id; ts; node; author; kind; key; body; refs; active;
    resolved_at; resolution; resolves_id }

let case_kind_codec_and_jsonl_roundtrip _ =
  List.iter (fun s ->
      match Scratchpad.kind_of_string s with
      | Some k -> assert_equal ~printer:Fun.id s (Scratchpad.kind_to_string k)
      | None -> assert_failure ("expected valid kind: " ^ s))
    Scratchpad.valid_kinds;
  assert_equal None (Scratchpad.kind_of_string "bogus");
  let entries = [
    mk ~id:"sp-1" ~node:"node-a-1" ~kind:Scratchpad.Gotcha ~key:"k1" ~refs:[ "src/a.ml"; "src/b.ml" ] "gotcha 1";
    mk ~id:"sp-2" ~kind:Scratchpad.Handoff "handoff note";
    mk ~id:"sp-3" ~kind:Scratchpad.Decision ~key:"k2" ~active:false
      ~resolved_at:"2026-12-01T01:00:00Z" ~resolution:"settled" "decided";
  ] in
  let text = String.concat "" (List.map Scratchpad.serialize_line entries) in
  assert_equal entries (Scratchpad.parse_jsonl text);
  (* Malformed lines, blank lines, unknown kinds, missing body are skipped cleanly *)
  let messy =
    "\n  \nnot json\n{\"id\":\"sp-9\",\"kind\":\"bogus\",\"body\":\"x\"}\n{\"id\":\"sp-10\",\"kind\":\"fact\",\"body\":\"\"}\n"
    ^ text ^ "{truncated" in
  assert_equal entries (Scratchpad.parse_jsonl messy)

let case_fold_upsert_resolve_reopen_and_unkeyed_id _ =
  let e1 = mk ~id:"sp-1" ~node:"node-a-1" ~kind:Scratchpad.Gotcha ~key:"k1" ~refs:[ "src/a.ml" ] "v1" in
  let e2 = mk ~id:"sp-2" ~node:"node-a-1" ~kind:Scratchpad.Gotcha ~key:"k1" ~refs:[ "src/a.ml" ] "v2" in
  let e3 = mk ~id:"sp-3" ~node:"node-b-1" ~kind:Scratchpad.Fact "f1" in
  let raw = [ e1; e2; e3 ] in
  let f1 = Scratchpad.fold raw in
  assert_equal ~printer:(fun xs -> String.concat "," xs) [ "sp-2"; "sp-3" ]
    (List.map (fun (e : Scratchpad.entry) -> e.id) f1);
  assert_equal ~printer:Fun.id "v2" (List.hd f1).body;
  (* Resolve keyed entry k1 *)
  let e4 = match Scratchpad.resolve_target ~entries:raw ~key:(Some "k1") ~id:None
      ~ts:"2026-12-01T02:00:00Z" ~author:"agy:s1" ~reason:(Some "fixed") with
    | Ok e -> e
    | Error m -> assert_failure m in
  assert_equal ~printer:Fun.id "sp-4" e4.id;
  assert_bool "resolved active=false" (not e4.active);
  assert_equal ~printer:Fun.id "v2" e4.body;
  assert_equal (Some "fixed") e4.resolution;
  assert_equal None e4.resolves_id;
  let raw2 = raw @ [ e4 ] in
  let f2 = Scratchpad.fold raw2 in
  assert_equal ~printer:(fun xs -> String.concat "," xs) [ "sp-4"; "sp-3" ]
    (List.map (fun (e : Scratchpad.entry) -> e.id) f2);
  assert_equal ~printer:string_of_int 0 (List.length (Scratchpad.active_gotchas raw2));
  assert_equal ~printer:string_of_int 1 (List.length (Scratchpad.filter ~active:true f2));
  (* Re-open k1 with a new add *)
  let e5 = mk ~id:"sp-5" ~node:"node-a-1" ~kind:Scratchpad.Gotcha ~key:"k1" "v3 reopened" in
  let raw3 = raw2 @ [ e5 ] in
  assert_equal ~printer:string_of_int 1 (List.length (Scratchpad.active_gotchas raw3));
  assert_equal ~printer:Fun.id "v3 reopened" (List.hd (Scratchpad.active_gotchas raw3)).body;
  (* Resolve unkeyed entry sp-3 by --id *)
  let e6 = match Scratchpad.resolve_target ~entries:raw3 ~key:None ~id:(Some "sp-3")
      ~ts:"2026-12-01T03:00:00Z" ~author:"agy:s1" ~reason:(Some "done") with
    | Ok e -> e
    | Error m -> assert_failure m in
  assert_equal (Some "sp-3") e6.resolves_id;
  assert_bool "sp-3 resolved active=false" (not e6.active);
  let f4 = Scratchpad.fold (raw3 @ [ e6 ]) in
  assert_equal ~printer:string_of_int 2 (List.length f4);
  assert_equal ~printer:string_of_int 1 (List.length (Scratchpad.filter ~active:true f4));
  (* Missing target fails *)
  (match Scratchpad.resolve_target ~entries:raw3 ~key:(Some "missing") ~id:None
      ~ts:"2026-12-01T03:00:00Z" ~author:"a" ~reason:None with
   | Error _ -> ()
   | Ok _ -> assert_failure "expected missing key error")

let case_filters_json_parse_and_renderers _ =
  let entries = [
    mk ~id:"sp-1" ~node:"node-a-1" ~kind:Scratchpad.Gotcha ~key:"g1" ~refs:[ "src/x.ml" ] "watch out";
    mk ~id:"sp-2" ~node:"node-b-1" ~kind:Scratchpad.Todo ~active:false ~resolution:"shipped" "todo item";
  ] in
  assert_equal ~printer:string_of_int 1
    (List.length (Scratchpad.filter ~node:"node-a-1" entries));
  assert_equal ~printer:string_of_int 1
    (List.length (Scratchpad.filter ~kind:Scratchpad.Todo entries));
  let j = Scratchpad.read_to_json ~quest:"q-demo" ~entries in
  let open Yojson.Safe.Util in
  assert_bool "ok" (to_bool (member "ok" j));
  assert_equal ~printer:string_of_int 2 (to_int (member "count" j));
  assert_equal ~printer:string_of_int 1 (to_int (member "active_count" j));
  let md = Scratchpad.read_to_md ~quest:"q-demo" ~entries in
  assert_bool "md has header" (Tx.contains md "# Scratchpad: q-demo");
  assert_bool "md has gotcha" (Tx.contains md "**[gotcha]**");
  assert_bool "md has refs" (Tx.contains md "src/x.ml");
  assert_bool "md has resolution" (Tx.contains md "resolution: shipped");
  let empty_md = Scratchpad.read_to_md ~quest:"q-demo" ~entries:[] in
  assert_bool "empty md message" (Tx.contains empty_md "No scratchpad entries.");
  (* parse_add_json *)
  (match Scratchpad.parse_add_json {|{"kind":"handoff","node":"node-a-1","key":"h1","body":"next","refs":["Makefile"]}|} with
   | Ok s ->
       assert_equal Scratchpad.Handoff s.as_kind;
       assert_equal ~printer:Fun.id "node-a-1" s.as_node;
       assert_equal (Some "h1") s.as_key;
       assert_equal ~printer:Fun.id "next" s.as_body;
       assert_equal [ "Makefile" ] s.as_refs
   | Error m -> assert_failure m);
  assert_bool "missing body rejected" (Result.is_error (Scratchpad.parse_add_json {|{"kind":"fact"}|}));
  assert_bool "bad kind rejected" (Result.is_error (Scratchpad.parse_add_json {|{"kind":"nope","body":"x"}|}));
  assert_bool "bad json rejected" (Result.is_error (Scratchpad.parse_add_json "{not json"));
  assert_bool "non-object rejected" (Result.is_error (Scratchpad.parse_add_json "[1,2]"))

let init_temp_git_repo dir =
  let mkdir_if_missing p =
    if not (Sys.file_exists p) then Unix.mkdir p 0o755 in
  mkdir_if_missing dir;
  let git_dir = Filename.concat dir ".git" in
  mkdir_if_missing git_dir;
  mkdir_if_missing (Filename.concat git_dir "objects");
  let oc = open_out_bin (Filename.concat git_dir "HEAD") in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () ->
      output_string oc "ref: refs/heads/master\n")

let case_scratchpad_io_sqlite_lifecycle_and_slug_guard _ =
  let base = Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "bp3-sp-test-%d-%d" (Unix.getpid ()) (Random.int 1_000_000)) in
  Unix.mkdir base 0o755;
  let repo = Filename.concat base "repo" in
  let db_path = Filename.concat base "bp3.sqlite" in
  let cleanup () =
    let rec rm p =
      if Sys.file_exists p then
        if Sys.is_directory p then begin
          Array.iter (fun n -> rm (Filename.concat p n)) (Sys.readdir p);
          Unix.rmdir p
        end else Unix.unlink p in
    (try rm base with Sys_error _ | Unix.Unix_error _ -> ()) in
  Fun.protect ~finally:cleanup (fun () ->
      init_temp_git_repo repo;
      (* Invalid slug rejected before touching disk *)
      assert_bool "traversal slug rejected" (Result.is_error (Scratchpad_io.validate_quest_slug "../evil"));
      assert_bool "uppercase slug rejected" (Result.is_error (Scratchpad_io.validate_quest_slug "Bad_Slug"));
      (* Read on absent quest stays strictly read-only (no SQLite DB or .git/bp3 created) *)
      (match Scratchpad_io.read_folded_in ~root:repo ~db_path "q-demo" with
       | Ok [] -> ()
       | _ -> assert_failure "expected empty read");
      assert_bool "read creates no bp3.sqlite" (not (Sys.file_exists db_path));
      assert_bool "read creates no .git/bp3" (not (Sys.file_exists (Filename.concat (Filename.concat repo ".git") "bp3")));
      (* Blank resolve target rejected as Usage without creating DB *)
      (match Scratchpad_io.resolve_in ~root:repo ~db_path ~quest:"q-blank" ~key:(Some "   ") ~id:None
          ~author:"agy:test" ~reason:None () with
       | Error (`Usage _) -> ()
       | _ -> assert_failure "expected Usage for blank key");
      assert_bool "blank resolve creates no bp3.sqlite" (not (Sys.file_exists db_path));
      (* Add + upsert + resolve under fixed clock *)
      Clock.with_fixed 1_796_100_000. (fun () ->
          let e1 = match Scratchpad_io.add_in ~root:repo ~db_path ~quest:"q-demo" ~node:"node-a-1"
              ~author:"agy:test" ~kind:Scratchpad.Gotcha ~key:(Some "mac") ~body:"first" ~refs:[ "a.ml" ] () with
            | Ok e -> e
            | Error _ -> assert_failure "add e1 failed" in
          assert_equal ~printer:Fun.id "sp-1" e1.id;
          let e2 = match Scratchpad_io.add_in ~root:repo ~db_path ~quest:"q-demo" ~node:"node-a-1"
              ~author:"agy:test" ~kind:Scratchpad.Gotcha ~key:(Some "mac") ~body:"second" ~refs:[ "a.ml" ] () with
            | Ok e -> e
            | Error _ -> assert_failure "add e2 failed" in
          assert_equal ~printer:Fun.id "sp-2" e2.id;
          let folded = Result.get_ok (Scratchpad_io.read_folded_in ~root:repo ~db_path "q-demo") in
          assert_equal ~printer:string_of_int 1 (List.length folded);
          assert_equal ~printer:Fun.id "second" (List.hd folded).body;
          (match Scratchpad_io.resolve_in ~root:repo ~db_path ~quest:"q-demo" ~key:(Some "mac") ~id:None
              ~author:"agy:test" ~reason:(Some "resolved") () with
           | Ok r -> assert_equal ~printer:Fun.id "sp-3" r.id; assert_bool "inactive" (not r.active)
           | Error _ -> assert_failure "resolve failed");
          (match Scratchpad_io.resolve_in ~root:repo ~db_path ~quest:"q-demo" ~key:(Some "nope") ~id:None
              ~author:"agy:test" ~reason:None () with
           | Error (`Not_found _) -> ()
           | _ -> assert_failure "expected Not_found");
          (* Keyed add with whitespace padding + resolve with empty reason stays inactive after reload *)
          let e_pad = match Scratchpad_io.add_in ~root:repo ~db_path ~quest:"q-demo" ~node:"node-b-1"
              ~author:"agy:test" ~kind:Scratchpad.Gotcha ~key:(Some " k-pad ")
              ~body:"padded-entry" ~refs:[ "  src/a.ml  "; ""; "   " ] () with
            | Ok e -> e
            | Error _ -> assert_failure "add padded failed" in
          assert_equal [ "src/a.ml" ] e_pad.refs;
          (match Scratchpad_io.resolve_in ~root:repo ~db_path ~quest:"q-demo" ~key:(Some " k-pad ") ~id:None
              ~author:"agy:test" ~reason:None () with
           | Ok r -> assert_bool "resolved without reason" (not r.active)
           | Error _ -> assert_failure "resolve padded failed");
          let folded_res = Result.get_ok (Scratchpad_io.read_folded_in ~root:repo ~db_path "q-demo") in
          assert_bool "k-pad is inactive in SQLite after reload"
            (List.exists (fun (e : Scratchpad.entry) -> e.key = Some "k-pad" && not e.active && e.resolution = None) folded_res);
          (* Unkeyed add_in -> resolve_in by --id persists across reload *)
          let u1 = Result.get_ok (Scratchpad_io.add_in ~root:repo ~db_path ~quest:"q-demo" ~node:""
              ~author:"agy:test" ~kind:Scratchpad.Todo ~key:None ~body:"unkeyed-item" ~refs:[] ()) in
          let u_res = match Scratchpad_io.resolve_in ~root:repo ~db_path ~quest:"q-demo" ~key:None ~id:(Some (" " ^ u1.id ^ " "))
              ~author:"agy:test" ~reason:(Some "done") () with
            | Ok r -> r
            | Error _ -> assert_failure "resolve unkeyed by id failed" in
          assert_equal (Some u1.id) u_res.resolves_id;
          let folded_u = Result.get_ok (Scratchpad_io.read_folded_in ~root:repo ~db_path "q-demo") in
          assert_bool "unkeyed entry resolved in SQLite"
            (List.exists (fun (e : Scratchpad.entry) -> e.body = "unkeyed-item" && not e.active) folded_u);
          (* Zero .git/bp3/scratchpad or .jsonl/.lock files anywhere *)
          assert_bool "no .git/bp3/scratchpad created"
            (not (Sys.file_exists (Filename.concat (Filename.concat repo ".git") "bp3/scratchpad")))))

let law_sqlite_add_resolve_matches_pure_fold =
  let open QCheck2.Gen in
  let gen_kind = oneof_list [ Scratchpad.Fact; Gotcha; Handoff; Todo; Decision ] in
  let gen_key = oneof_list [ None; None; Some "k1"; Some "k2" ] in
  let gen_op =
    oneof [
      map (fun (k, key, n) -> `Add (k, key, Printf.sprintf "body-%d" n))
        (triple gen_kind gen_key (int_range 1 50));
      map (fun key -> `ResolveKey key) (oneof_list [ "k1"; "k2" ]);
      map (fun idx -> `ResolveIdIdx idx) (int_range 0 5);
    ] in
  let counter = ref 0 in
  let base = Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "bp3-sp-qc-%d-%d" (Unix.getpid ()) (Random.int 1_000_000)) in
  Unix.mkdir base 0o755;
  let repo = Filename.concat base "repo" in
  init_temp_git_repo repo;
  let db_path = Filename.concat base "bp3.sqlite" in
  at_exit (fun () ->
      let rec rm p =
        if Sys.file_exists p then
          if Sys.is_directory p then begin
            Array.iter (fun n -> rm (Filename.concat p n)) (Sys.readdir p);
            Unix.rmdir p
          end else Unix.unlink p in
      try rm base with Sys_error _ | Unix.Unix_error _ -> ());
  QCheck2.Test.make ~count:25 ~name:"law_sqlite_add_resolve_matches_pure_fold"
    (list_size (int_range 1 10) gen_op)
    (fun ops ->
      incr counter;
      let quest = Printf.sprintf "q-qc-%d" !counter in
      Clock.with_fixed 1_796_200_000. (fun () ->
          let step pure_raw = function
            | `Add (kind, key, body) ->
                let e = Result.get_ok
                  (Scratchpad_io.add_in ~root:repo ~db_path ~quest ~node:"n1"
                     ~author:"qc" ~kind ~key ~body ~refs:[] ()) in
                pure_raw @ [ e ]
            | `ResolveKey k ->
                let pure_res =
                  Scratchpad.resolve_target ~entries:pure_raw ~key:(Some k) ~id:None
                    ~ts:(Gitx.now_ts ()) ~author:"qc" ~reason:(Some "ok") in
                let db_res =
                  Scratchpad_io.resolve_in ~root:repo ~db_path ~quest ~key:(Some k) ~id:None
                    ~author:"qc" ~reason:(Some "ok") () in
                (match pure_res, db_res with
                 | Ok _, Ok e -> pure_raw @ [ e ]
                 | Error _, Error (`Not_found _) -> pure_raw
                 | _ -> assert false)
            | `ResolveIdIdx idx ->
                let unkeyed =
                  Scratchpad.fold pure_raw
                  |> List.filter (fun (e : Scratchpad.entry) -> e.key = None) in
                let tid =
                  match List.nth_opt unkeyed idx with
                  | Some e -> Option.value e.resolves_id ~default:e.id
                  | None -> "sp-999" in
                let pure_res =
                  Scratchpad.resolve_target ~entries:pure_raw ~key:None ~id:(Some tid)
                    ~ts:(Gitx.now_ts ()) ~author:"qc" ~reason:(Some "done") in
                let db_res =
                  Scratchpad_io.resolve_in ~root:repo ~db_path ~quest ~key:None ~id:(Some tid)
                    ~author:"qc" ~reason:(Some "done") () in
                (match pure_res, db_res with
                 | Ok _, Ok e -> pure_raw @ [ e ]
                 | Error _, Error (`Not_found _) -> pure_raw
                 | _ -> assert false) in
          let pure_raw = List.fold_left step [] ops in
          let db_folded = Result.get_ok (Scratchpad_io.read_folded_in ~root:repo ~db_path quest) in
          let pure_folded = Scratchpad.fold pure_raw in
          db_folded = pure_folded))

let law_fold_idempotent_unique_keys_and_jsonl_roundtrip =
  let open QCheck2.Gen in
  let gen_kind = oneof_list [ Scratchpad.Fact; Gotcha; Handoff; Todo; Decision ] in
  let gen_key = oneof_list [ None; None; Some "k1"; Some "k2"; Some "k3" ] in
  let gen_item = triple gen_kind gen_key (pair bool (int_range 1 99)) in
  QCheck2.Test.make ~count:250 ~name:"law_fold_idempotent_unique_keys_and_jsonl_roundtrip"
    (list_size (int_range 0 20) gen_item)
    (fun items ->
      let entries = List.mapi (fun idx (kind, key, (active, n)) ->
          mk ~id:(Printf.sprintf "sp-%d" (idx + 1)) ~kind ?key ~active
            (Printf.sprintf "body-%d" n)) items in
      let text = String.concat "" (List.map Scratchpad.serialize_line entries) in
      let rt_ok = Scratchpad.parse_jsonl text = entries in
      let folded = Scratchpad.fold entries in
      let idem_ok = Scratchpad.fold folded = folded in
      let keys = List.filter_map (fun (e : Scratchpad.entry) -> e.key) folded in
      let unique_keys_ok = List.length keys = List.length (List.sort_uniq String.compare keys) in
      let gotchas = Scratchpad.active_gotchas entries in
      let gotchas_ok = List.for_all (fun (e : Scratchpad.entry) -> e.active && e.kind = Scratchpad.Gotcha) gotchas in
      rt_ok && idem_ok && unique_keys_ok && gotchas_ok)

let () =
  run_test_tt_main
    ("scratchpad" >::: [
       "case_kind_codec_and_jsonl_roundtrip" >:: case_kind_codec_and_jsonl_roundtrip;
       "case_fold_upsert_resolve_reopen_and_unkeyed_id" >:: case_fold_upsert_resolve_reopen_and_unkeyed_id;
       "case_filters_json_parse_and_renderers" >:: case_filters_json_parse_and_renderers;
       "case_scratchpad_io_sqlite_lifecycle_and_slug_guard" >:: case_scratchpad_io_sqlite_lifecycle_and_slug_guard;
       QCheck_ounit.to_ounit2_test law_sqlite_add_resolve_matches_pure_fold;
       QCheck_ounit.to_ounit2_test law_fold_idempotent_unique_keys_and_jsonl_roundtrip;
     ])
