open Sandbox

let fixtures = "test/eval_consumer"

let versions ~env root =
  let* compiler = run ~env root ["ocamlc"; "-version"] in
  let* dune_version = run ~env root ["dune"; "--version"] in
  Printf.printf "ocaml=%s dune=%s\n" (String.trim compiler) (String.trim dune_version);
  Ok ()

let rec interfaces dir =
  Sys.readdir dir |> Array.to_list |> List.concat_map (fun file ->
    let path = dir / file in
    if Sys.is_directory path then interfaces path
    else if Filename.check_suffix file ".cmi" then [path] else [])

let install ~env root =
  let producer = root / "producer" and prefix = root / "prefix" in
  Unix.mkdir producer 0o700;
  copy "dune-project" (producer / "dune-project");
  copy "evals" (producer / "evals");
  let* _ = dune ~env producer "build" ["@install"] in
  let* _ = dune ~env producer "install" ["--prefix"; prefix; "bp3"] in
  let lib = prefix / "lib" in
  let package = lib / "bp3" in
  let public = package / "evals" in
  let expected = ["bp3"; "bp3__Evals"; "bp3__Export"; "bp3__Review"]
    |> List.map (fun name -> public / (name ^ ".cmi")) in
  let libraries = read (package / "dune-package") |> String.split_on_char '\n'
    |> List.filter (String.starts_with ~prefix:" (name ") in
  if libraries <> [" (name bp3.evals)"] || List.sort String.compare (interfaces lib) <> expected
     || Unix.realpath public <> public
  then Error "expected only bp3.evals and its four installed interfaces"
  else Ok (lib, public)

let consumer dir =
  Unix.mkdir dir 0o700;
  write (dir / "dune-project") "(lang dune 3.0)\n";
  write (dir / "dune") "(executable (name example) (modules example) (libraries bp3.evals))\n";
  copy (fixtures / "example.ml") (dir / "example.ml")

let reject name expected = function
  | Error msg when List.for_all (contains msg) expected ->
      Printf.printf "%s: rejected\n" name;
      Ok ()
  | Error msg -> Error (name ^ ": unexpected diagnostic: " ^ msg)
  | Ok _ -> Error (name ^ ": unexpectedly accepted")

let without_prefix ~env dir =
  consumer dir;
  dune ~env dir "build" ["example.exe"]
  |> reject "without-prefix" ["Library \"bp3.evals\" not found"]

let positive ~env dir public =
  consumer dir;
  let* log = dune ~capture:`Stderr ~env dir "build" ["--display"; "verbose"; "example.exe"] in
  let commands = String.split_on_char '\n' log in
  let compiled line =
    contains line "-impl example.ml" &&
    (contains line ("-I " ^ public ^ " ") || contains line ("-I '" ^ public ^ "' "))
  in
  if not (List.exists compiled commands) then Error "compiler did not use the private install"
  else (
    Printf.printf "library=%s\n" public;
    let* output = run ~env dir ["./_build/default/example.exe"] in
    print_string output;
    Ok ())

let negatives ~env dir public =
  let check name expected =
    let file = name ^ ".ml" in
    copy (fixtures / "negative" / file) (dir / file);
    run ~env dir ["ocamlc"; "-color"; "never"; "-I"; public; "-i"; file]
    |> reject name (file :: expected)
  in
  let* () = check "helper" ["Unbound value"; "Bp3.Evals.verdict_of_differences"] in
  let* () = check "answer" ["prediction"; "expected of type"; "answer"] in
  let* () = check "batch" ["private type"; "batch"] in
  check "encoder" ["Not_granted"; "encoder_error"]

let proof root =
  let env = environment root in
  let* () = stage "tools" (fun () -> versions ~env root) in
  let* lib, public = stage "install" (fun () -> install ~env root) in
  let* () = stage "isolation" (fun () -> without_prefix ~env (root / "negative")) in
  let env = ("OCAMLPATH=" ^ lib) :: env and dir = root / "positive" in
  let* () = stage "example" (fun () -> positive ~env dir public) in
  stage "interfaces" (fun () -> negatives ~env dir public)

let () =
  if Array.length Sys.argv <> 1 then (prerr_endline "usage: probe"; exit 2);
  print_endline "mode=routine";
  match stage "proof" (fun () -> with_root proof) with
  | Ok () -> ()
  | Error msg -> prerr_endline msg; exit 1
