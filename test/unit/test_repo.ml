(* Unit tests for src/repo/ (bp3_repo: v2 repo_id, mode, ephemeral /tmp guard).
   case_ = named example or boundary, law_ = QCheck2 property. *)
open OUnit2

let with_temp_dir f =
  let d = Filename.temp_dir "bp3-test-repo." "" in
  let rec rm_rf p =
    match Unix.lstat p with
    | { Unix.st_kind = Unix.S_DIR; _ } ->
        Array.iter
          (fun e -> rm_rf (Filename.concat p e))
          (try Sys.readdir p with Sys_error _ -> [||]);
        (try Unix.rmdir p with Unix.Unix_error _ -> ())
    | _ -> (try Unix.unlink p with Unix.Unix_error _ -> ())
    | exception Unix.Unix_error _ -> ()
  in
  Fun.protect ~finally:(fun () -> rm_rf d) (fun () -> f d)

let init_git_repo dir =
  Unix.mkdir dir 0o755;
  let _, c1 = Repo_store.run_git_capture dir [ "init"; "-q"; "-b"; "master" ] in
  assert_equal ~printer:string_of_int 0 c1;
  let _, c2 = Repo_store.run_git_capture dir [ "config"; "user.email"; "t@t.t" ] in
  assert_equal ~printer:string_of_int 0 c2;
  let _, c3 = Repo_store.run_git_capture dir [ "config"; "user.name"; "t" ] in
  assert_equal ~printer:string_of_int 0 c3;
  let f = Filename.concat dir "README.md" in
  let oc = open_out f in
  output_string oc "hi\n";
  close_out oc;
  let _, c4 = Repo_store.run_git_capture dir [ "add"; "." ] in
  assert_equal ~printer:string_of_int 0 c4;
  let _, c5 = Repo_store.run_git_capture dir [ "commit"; "-qm"; "init" ] in
  assert_equal ~printer:string_of_int 0 c5

let capture_stdout f =
  let r, w = Unix.pipe () in
  let saved = Unix.dup Unix.stdout in
  flush stdout;
  Unix.dup2 w Unix.stdout;
  Unix.close w;
  let res =
    Fun.protect
      ~finally:(fun () ->
        flush stdout;
        Unix.dup2 saved Unix.stdout;
        Unix.close saved)
      f
  in
  let ic = Unix.in_channel_of_descr r in
  let out = Fun.protect ~finally:(fun () -> close_in ic) (fun () -> In_channel.input_all ic) in
  (res, out)

let case_add_list_dedup_conflict_and_remove _ =
  with_temp_dir (fun d ->
      let db_path = Filename.concat d "bp3.sqlite" in
      let r1 = Filename.concat d "My_Predictor" in
      let r2 = Filename.concat d "other-app" in
      let wt = Filename.concat d "wt-predictor" in
      init_git_repo r1;
      init_git_repo r2;
      let _, cw = Repo_store.run_git_capture r1 [ "worktree"; "add"; "-q"; "-b"; "feat"; wt ] in
      assert_equal ~printer:string_of_int 0 cw;
      (* Auto-derived slug lowercases and replaces underscores *)
      let a = Repo_store.add ~db_path ~path:r1 () in
      assert_bool "repo_id > 0" (a.repo_id > 0);
      assert_equal ~printer:Fun.id "my-predictor" a.name;
      assert_equal ~printer:Fun.id "host" a.mode;
      assert_equal ~printer:Fun.id (Unix.realpath r1) a.root_path;
      (* Adding from a worktree resolves to the exact same main root -> idempotent upsert *)
      let a_wt = Repo_store.add ~db_path ~path:wt () in
      assert_equal ~printer:string_of_int a.repo_id a_wt.repo_id;
      assert_equal ~printer:Fun.id "my-predictor" a_wt.name;
      assert_equal ~printer:Fun.id a.root_path a_wt.root_path;
      (* Duplicate name bound to different path -> E_EXISTS *)
      (match Repo_store.add ~db_path ~path:r2 ~name:"my-predictor" () with
       | _ -> assert_failure "expected E_EXISTS on duplicate name"
       | exception Db.Error (code, json) ->
           assert_equal ~printer:string_of_int 1 code;
           assert_equal ~printer:Fun.id "E_EXISTS"
             Yojson.Safe.Util.(json |> member "error" |> member "code" |> to_string));
      (* Duplicate path bound to different name -> E_EXISTS *)
      (match Repo_store.add ~db_path ~path:r1 ~name:"alias-pred" () with
       | _ -> assert_failure "expected E_EXISTS on duplicate path"
       | exception Db.Error (code, json) ->
           assert_equal ~printer:string_of_int 1 code;
           assert_equal ~printer:Fun.id "E_EXISTS"
             Yojson.Safe.Util.(json |> member "error" |> member "code" |> to_string));
      let b = Repo_store.add ~db_path ~path:r2 ~name:"esc3" () in
      assert_equal ~printer:Fun.id "esc3" b.name;
      let all = Repo_store.list ~db_path () in
      assert_equal ~printer:(String.concat ",") [ "esc3"; "my-predictor" ]
        (List.map (fun (x : Repo_store.repo) -> x.name) all);
      (* CLI table includes mode + remove + E_NOT_FOUND *)
      let rc_t, out_t = capture_stdout (fun () -> Repo_cli.run ~db_path [ "list"; "--format"; "table" ]) in
      assert_equal ~printer:string_of_int 0 rc_t;
      assert_bool "table lists name and mode"
        (String.starts_with ~prefix:"name" out_t && Db.contains_substr ~sub:"mode" out_t);
      Repo_store.remove ~db_path "esc3";
      (match Repo_store.remove ~db_path "esc3" with
       | () -> assert_failure "expected E_NOT_FOUND on second remove"
       | exception Db.Error (code, json) ->
           assert_equal ~printer:string_of_int 2 code;
           assert_equal ~printer:Fun.id "E_NOT_FOUND"
             Yojson.Safe.Util.(json |> member "error" |> member "code" |> to_string)))

let case_ephemeral_tmp_path_guard _ =
  assert_bool "/tmp exact" (Repo_store.is_ephemeral_path "/tmp");
  assert_bool "/tmp child" (Repo_store.is_ephemeral_path "/tmp/bp3-probe-123");
  assert_bool "/private/tmp child" (Repo_store.is_ephemeral_path "/private/tmp/foo");
  assert_bool "/var/folders child" (Repo_store.is_ephemeral_path "/var/folders/ab/cd/T/x");
  assert_bool "/private/var/folders child"
    (Repo_store.is_ephemeral_path "/private/var/folders/ab/cd/T/x");
  assert_bool "/tmpish is NOT /tmp" (not (Repo_store.is_ephemeral_path "/tmpish/repo"));
  assert_bool "normal user repo is NOT ephemeral"
    (not (Repo_store.is_ephemeral_path "/Users/whycz/m/bp3"));
  (* Explicit db_path registers /tmp repo normally (test isolation). *)
  with_temp_dir (fun d ->
      let db_path = Filename.concat d "explicit.sqlite" in
      let r = Filename.concat d "scratch-repo" in
      init_git_repo r;
      (match Repo_store.auto_register ~db_path ~path:r () with
       | Some reg -> assert_equal ~printer:Fun.id "scratch-repo" reg.name
       | None -> assert_failure "expected auto_register to succeed when db_path is explicit");
      (* Verify self mode detection when src/quest + bin/bp3 are tracked *)
      let self_r = Filename.concat d "bp3-self" in
      init_git_repo self_r;
      Unix.mkdir (Filename.concat self_r "src") 0o755;
      Unix.mkdir (Filename.concat self_r "src/quest") 0o755;
      Unix.mkdir (Filename.concat self_r "bin") 0o755;
      let oc1 = open_out (Filename.concat self_r "src/quest/main.ml") in
      output_string oc1 "let () = ()\n";
      close_out oc1;
      let oc2 = open_out (Filename.concat self_r "bin/bp3") in
      output_string oc2 "#!/bin/sh\n";
      close_out oc2;
      let _, ca = Repo_store.run_git_capture self_r [ "add"; "." ] in
      assert_equal ~printer:string_of_int 0 ca;
      let _, cc = Repo_store.run_git_capture self_r [ "commit"; "-qm"; "self" ] in
      assert_equal ~printer:string_of_int 0 cc;
      let reg_self = Repo_store.add ~db_path ~path:self_r () in
      assert_equal ~printer:Fun.id "self" reg_self.mode)

let case_non_git_path_and_help _ =
  with_temp_dir (fun d ->
      let db_path = Filename.concat d "no-create.sqlite" in
      let rc_h, _ = capture_stdout (fun () -> Repo_cli.run ~db_path [ "-h" ]) in
      assert_equal ~printer:string_of_int 0 rc_h;
      assert_bool "-h never creates DB" (not (Sys.file_exists db_path));
      let plain = Filename.concat d "not-a-repo" in
      Unix.mkdir plain 0o755;
      match Repo_store.add ~db_path ~path:plain () with
      | _ -> assert_failure "expected E_NOT_FOUND for non-git dir"
      | exception Db.Error (code, json) ->
          assert_equal ~printer:string_of_int 2 code;
          assert_equal ~printer:Fun.id "E_NOT_FOUND"
            Yojson.Safe.Util.(json |> member "error" |> member "code" |> to_string))

let case_project_with_spaces_regression _ =
  with_temp_dir (fun d ->
      let db_path = Filename.concat d "spaces.sqlite" in
      let spaced = Filename.concat d "project with spaces" in
      init_git_repo spaced;
      assert_equal (Ok "project-with-spaces") (Db.slugify "project with spaces");
      let r = Repo_store.add ~db_path ~path:spaced () in
      assert_equal ~printer:Fun.id "project-with-spaces" r.name;
      assert_equal ~printer:Fun.id (Unix.realpath spaced) r.root_path;
      (* Aliased repo with punctuation-only basename refreshes cleanly when --name is omitted *)
      let punct = Filename.concat d "___" in
      init_git_repo punct;
      let a = Repo_store.add ~db_path ~path:punct ~name:"punct-alias" () in
      assert_equal ~printer:Fun.id "punct-alias" a.name;
      let refreshed = Repo_store.add ~db_path ~path:punct () in
      assert_equal ~printer:Fun.id "punct-alias" refreshed.name;
      assert_equal ~printer:Fun.id a.root_path refreshed.root_path)

let law_slugify_always_produces_valid_slug_or_error =
  let open QCheck2.Gen in
  let ascii_dir =
    string_size
      ~gen:
        (oneof
           [
             char_range 'a' 'z';
             char_range 'A' 'Z';
             char_range '0' '9';
             return ' ';
             return '_';
             return '.';
             return '-';
             return '!';
           ])
      (int_range 1 24)
  in
  QCheck2.Test.make ~count:300 ~name:"law_slugify_always_produces_valid_slug_or_error" ascii_dir
    (fun raw ->
      let has_alnum =
        String.exists
          (fun c ->
            let c = Char.lowercase_ascii c in
            (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9'))
          raw
      in
      match Db.slugify raw with
      | Ok s -> has_alnum && Db.valid_slug s && Db.slugify s = Ok s
      | Error _ -> not has_alnum)

let () =
  run_test_tt_main
    ("repo"
     >::: [
            "case_add_list_dedup_conflict_and_remove" >:: case_add_list_dedup_conflict_and_remove;
            "case_ephemeral_tmp_path_guard" >:: case_ephemeral_tmp_path_guard;
            "case_non_git_path_and_help" >:: case_non_git_path_and_help;
            "case_project_with_spaces_regression" >:: case_project_with_spaces_regression;
            QCheck_ounit.to_ounit2_test law_slugify_always_produces_valid_slug_or_error;
          ])
