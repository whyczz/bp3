open Sandbox

let revision = "220495857581abad01d70d8b537d02ed20e7af3a"

let extract ~env ~checkout dir =
  let path = Unix.realpath checkout in
  let git = tool_dir "git" / "git" in
  let env = ["GIT_CONFIG_NOSYSTEM=1"; "GIT_CONFIG_GLOBAL=/dev/null";
             "GIT_ALLOW_PROTOCOL="; "GIT_CEILING_DIRECTORIES=" ^ Filename.dirname path] @ env in
  let blob file =
    let argv = [git; "--no-replace-objects"; "--no-lazy-fetch"; "-C"; path;
                "cat-file"; "blob"; revision ^ ":src/" ^ file] in
    match run ~env dir argv with
    | Ok data -> write (dir / file) data; Ok ()
    | Error _ -> Error ("required local blob unavailable: " ^ revision ^ ":src/" ^ file)
  in
  let* () = blob "classifier.ml" in
  let* () = blob "eval.ml" in
  let* () = blob "store.ml" in
  Printf.printf "cap=%s\n" revision;
  Ok ()

let parity ~env dir =
  copy "test/eval_consumer/parity.ml" (dir / "parity.ml");
  let dune_file = dir / "dune" in
  write dune_file (read dune_file ^ {|
(executable
 (name parity)
 (modules parity classifier eval store)
 (libraries bp3.evals yojson sqlite3 unix))
|});
  let* _ = dune ~env dir "build" ["parity.exe"] in
  run ~env dir ["./_build/default/parity.exe"]
