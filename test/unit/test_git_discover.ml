(* Unit tests for src/db/git_discover.ml (zero-fork-cli-and-tests discover.1):
   zero-subprocess pure-FS .git / gitdir: / commondir discovery and
   files-backend HEAD / loose / packed-refs / symref / reftable reads. *)
open OUnit2

let sha1 = "0123456789abcdef0123456789abcdef01234567"
let sha2 = "fedcba9876543210fedcba9876543210fedcba98"
let sha3 = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

let rec rm_rf path =
  if Sys.file_exists path then
    let is_link =
      try (Unix.lstat path).Unix.st_kind = Unix.S_LNK
      with Unix.Unix_error _ -> false
    in
    if is_link then
      (try Unix.unlink path with Unix.Unix_error _ -> ())
    else if Sys.is_directory path then begin
      Array.iter (fun name -> rm_rf (Filename.concat path name)) (Sys.readdir path);
      try Unix.rmdir path with Unix.Unix_error _ -> ()
    end else
      try Unix.unlink path with Unix.Unix_error _ -> ()

let with_temp_dir f =
  let base = Filename.concat (Filename.get_temp_dir_name ()) "bp3-git-discover-test" in
  let dir = Printf.sprintf "%s-%d-%06x" base (Unix.getpid ()) (Random.int 0xffffff) in
  Db.mkdir_p dir;
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> f dir)

let write_file path content =
  Db.mkdir_p (Filename.dirname path);
  let oc = open_out path in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> output_string oc content)

let make_std_repo root =
  write_file (Filename.concat root ".git/HEAD") "ref: refs/heads/master\n";
  write_file (Filename.concat root ".git/refs/heads/master") (sha1 ^ "\n");
  Db.mkdir_p (Filename.concat root ".git/objects")

let case_standard_repo_nested_and_inside_dot_git _ =
  with_temp_dir (fun tmp ->
    let repo = Filename.concat tmp "repo" in
    let sub = Filename.concat repo "src/deep/dir" in
    make_std_repo repo;
    Db.mkdir_p sub;
    let canon_repo = Git_discover.canonicalize repo in
    let canon_git = Filename.concat canon_repo ".git" in
    let expected =
      Some { Git_discover.toplevel = canon_repo; git_dir = canon_git;
             common_dir = canon_git; main_root = canon_repo }
    in
    assert_equal expected (Git_discover.discover repo);
    assert_equal expected (Git_discover.discover sub);
    assert_equal (Some canon_repo) (Git_discover.toplevel sub);
    assert_equal (Some canon_git) (Git_discover.common_dir sub);
    assert_equal (Some canon_git) (Git_discover.git_dir sub);
    assert_bool "is_git_dir standard" (Git_discover.is_git_dir sub);
    (* Inside .git/ must return None *)
    assert_equal None (Git_discover.discover (Filename.concat repo ".git"));
    (* Nonexistent path inside repo must return None, never walk up *)
    assert_equal None (Git_discover.discover (Filename.concat repo "does/not/exist")))

let case_linked_desks_relative_and_absolute_commondir _ =
  with_temp_dir (fun tmp ->
    let main = Filename.concat tmp "main" in
    make_std_repo main;
    let canon_main = Git_discover.canonicalize main in
    let canon_common = Filename.concat canon_main ".git" in
    (* Linked desk 1: relative gitdir + relative commondir *)
    let wt1_meta = Filename.concat main ".git/worktrees/d1" in
    write_file (Filename.concat wt1_meta "HEAD") "ref: refs/heads/quest/d1\n";
    write_file (Filename.concat wt1_meta "commondir") "../..\n";
    let desk1 = Filename.concat tmp "desk1" in
    Db.mkdir_p (Filename.concat desk1 "nested");
    write_file (Filename.concat desk1 ".git") "gitdir: ../main/.git/worktrees/d1\n";
    let canon_desk1 = Git_discover.canonicalize desk1 in
    let canon_wt1 = Git_discover.canonicalize wt1_meta in
    assert_equal
      (Some { Git_discover.toplevel = canon_desk1; git_dir = canon_wt1;
              common_dir = canon_common; main_root = canon_main })
      (Git_discover.discover (Filename.concat desk1 "nested"));
    (* Linked desk 2: absolute gitdir + absolute commondir *)
    let wt2_meta = Filename.concat main ".git/worktrees/d2" in
    write_file (Filename.concat wt2_meta "HEAD") (sha2 ^ "\n");
    write_file (Filename.concat wt2_meta "commondir") (canon_common ^ "\n");
    let desk2 = Filename.concat tmp "desk2" in
    Db.mkdir_p desk2;
    write_file (Filename.concat desk2 ".git") ("gitdir: " ^ wt2_meta ^ "\n");
    let canon_desk2 = Git_discover.canonicalize desk2 in
    let canon_wt2 = Git_discover.canonicalize wt2_meta in
    assert_equal
      (Some { Git_discover.toplevel = canon_desk2; git_dir = canon_wt2;
              common_dir = canon_common; main_root = canon_main })
      (Git_discover.discover desk2))

let case_submodule_dangling_empty_bare_and_nongit _ =
  with_temp_dir (fun tmp ->
    (* Submodule: gitfile with no commondir *)
    let mod_meta = Filename.concat tmp "parent/.git/modules/sub" in
    write_file (Filename.concat mod_meta "HEAD") "ref: refs/heads/main\n";
    let sub = Filename.concat tmp "parent/sub" in
    Db.mkdir_p sub;
    write_file (Filename.concat sub ".git") "gitdir: ../.git/modules/sub\n";
    let canon_sub = Git_discover.canonicalize sub in
    let canon_meta = Git_discover.canonicalize mod_meta in
    assert_equal
      (Some { Git_discover.toplevel = canon_sub; git_dir = canon_meta;
              common_dir = canon_meta; main_root = canon_sub })
      (Git_discover.discover sub);
    (* Empty .git/ without HEAD rejected *)
    let empty_dotgit = Filename.concat tmp "empty-dotgit" in
    Db.mkdir_p (Filename.concat empty_dotgit ".git");
    assert_equal None (Git_discover.discover empty_dotgit);
    assert_bool "empty .git not git_dir" (not (Git_discover.is_git_dir empty_dotgit));
    (* Dangling gitdir: pointer rejected *)
    let dangling = Filename.concat tmp "dangling" in
    Db.mkdir_p dangling;
    write_file (Filename.concat dangling ".git") "gitdir: /nonexistent/path/to/gitdir\n";
    assert_equal None (Git_discover.discover dangling);
    (* Bare repo: requires BOTH HEAD file and objects/ dir *)
    let bare = Filename.concat tmp "bare.git" in
    write_file (Filename.concat bare "HEAD") "ref: refs/heads/master\n";
    Db.mkdir_p (Filename.concat bare "objects");
    assert_equal None (Git_discover.discover bare);
    assert_bool "bare repo is_git_dir" (Git_discover.is_git_dir bare);
    (* Stray HEAD file without objects/ dir is NOT a bare repo *)
    let stray = Filename.concat tmp "stray" in
    write_file (Filename.concat stray "HEAD") "not a repo\n";
    assert_bool "stray HEAD rejected" (not (Git_discover.is_git_dir stray));
    (* Non-git directory *)
    let plain = Filename.concat tmp "plain" in
    Db.mkdir_p plain;
    assert_equal None (Git_discover.discover plain);
    assert_bool "plain dir not git_dir" (not (Git_discover.is_git_dir plain)))

let case_symlink_canonicalization _ =
  with_temp_dir (fun tmp ->
    let real_repo = Filename.concat tmp "real-repo" in
    make_std_repo real_repo;
    let link_repo = Filename.concat tmp "link-repo" in
    Unix.symlink real_repo link_repo;
    let canon = Git_discover.canonicalize real_repo in
    assert_equal (Some canon) (Git_discover.toplevel link_repo))

let case_head_loose_packed_symref_and_reftable _ =
  with_temp_dir (fun tmp ->
    let repo = Filename.concat tmp "refs-repo" in
    make_std_repo repo;
    let info = Option.get (Git_discover.discover repo) in
    (* Born branch via loose ref *)
    assert_equal (Some (Git_discover.Branch ("master", Some sha1))) (Git_discover.read_head info);
    assert_equal (Some sha1) (Git_discover.resolve_branch info "master");
    assert_bool "has_local_branch loose" (Git_discover.has_local_branch info);
    (* Packed-refs fallback + loose precedence over packed *)
    write_file (Filename.concat repo ".git/packed-refs")
      ("# pack-refs with: peeled\n"
       ^ sha3 ^ " refs/heads/master\n"
       ^ sha2 ^ " refs/heads/packed-only\n"
       ^ "^" ^ sha1 ^ "\n"
       ^ sha2 ^ " refs/heads/nested/feat\n");
    (* Loose master (sha1) beats packed master (sha3) *)
    assert_equal (Some sha1) (Git_discover.resolve_branch info "master");
    (* Packed-only resolves cleanly *)
    assert_equal (Some sha2) (Git_discover.resolve_branch info "packed-only");
    assert_equal (Some sha2) (Git_discover.resolve_branch info "nested/feat");
    (* Symref chain + read_symref for origin/HEAD *)
    write_file (Filename.concat repo ".git/refs/remotes/origin/main") (sha2 ^ "\n");
    write_file (Filename.concat repo ".git/refs/remotes/origin/HEAD") "ref: refs/remotes/origin/main\n";
    assert_equal (Some "refs/remotes/origin/main") (Git_discover.read_symref info "refs/remotes/origin/HEAD");
    assert_equal (Some sha2) (Git_discover.resolve_ref info "refs/remotes/origin/HEAD");
    (* Symref loop capped at depth 8 -> None *)
    write_file (Filename.concat repo ".git/refs/heads/loop-a") "ref: refs/heads/loop-b\n";
    write_file (Filename.concat repo ".git/refs/heads/loop-b") "ref: refs/heads/loop-a\n";
    assert_equal None (Git_discover.resolve_branch info "loop-a");
    (* Unsafe ref traversal rejected *)
    assert_equal None (Git_discover.resolve_ref info "../HEAD");
    assert_equal None (Git_discover.resolve_ref info "/etc/passwd");
    (* Unborn branch *)
    let unborn = Filename.concat tmp "unborn" in
    write_file (Filename.concat unborn ".git/HEAD") "ref: refs/heads/main\n";
    Db.mkdir_p (Filename.concat unborn ".git/refs/heads");
    let uinfo = Option.get (Git_discover.discover unborn) in
    assert_equal (Some (Git_discover.Branch ("main", None))) (Git_discover.read_head uinfo);
    assert_bool "unborn has no local branch" (not (Git_discover.has_local_branch uinfo));
    (* Packed-only repo still reports has_local_branch = true *)
    write_file (Filename.concat unborn ".git/packed-refs") (sha1 ^ " refs/heads/main\n");
    assert_bool "packed-only has local branch" (Git_discover.has_local_branch uinfo);
    (* Detached HEAD *)
    let detached = Filename.concat tmp "detached" in
    write_file (Filename.concat detached ".git/HEAD") (sha2 ^ "\n");
    let dinfo = Option.get (Git_discover.discover detached) in
    assert_equal (Some (Git_discover.Detached sha2)) (Git_discover.read_head dinfo);
    (* Reftable fail-safe -> None / false *)
    Db.mkdir_p (Filename.concat repo ".git/reftable");
    assert_equal None (Git_discover.read_head info);
    assert_equal None (Git_discover.resolve_branch info "master");
    assert_equal None (Git_discover.read_symref info "refs/remotes/origin/HEAD");
    assert_bool "reftable has_local_branch false" (not (Git_discover.has_local_branch info)))

let () =
  Random.self_init ();
  run_test_tt_main
    ("git_discover" >::: [
       "case_standard_repo_nested_and_inside_dot_git" >:: case_standard_repo_nested_and_inside_dot_git;
       "case_linked_desks_relative_and_absolute_commondir" >:: case_linked_desks_relative_and_absolute_commondir;
       "case_submodule_dangling_empty_bare_and_nongit" >:: case_submodule_dangling_empty_bare_and_nongit;
       "case_symlink_canonicalization" >:: case_symlink_canonicalization;
       "case_head_loose_packed_symref_and_reftable" >:: case_head_loose_packed_symref_and_reftable;
     ])
