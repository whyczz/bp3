open Sandbox

let revision = "220495857581abad01d70d8b537d02ed20e7af3a"

let extract ~env ~checkout dir =
  let path = Unix.realpath checkout in
  let git = tool_dir "git" / "git" in
  let env = ["GIT_CONFIG_NOSYSTEM=1"; "GIT_CONFIG_GLOBAL=/dev/null";
             "GIT_ALLOW_PROTOCOL="; "GIT_CEILING_DIRECTORIES=" ^ Filename.dirname path] @ env in
  let blob file expected =
    let argv = [git; "--no-replace-objects"; "--no-lazy-fetch"; "-C"; path;
                "cat-file"; "blob"; revision ^ ":src/" ^ file] in
    match run ~env dir argv with
    | Ok data ->
        write (dir / file) data;
        let* oid = run ~env dir [git;"hash-object";"--no-filters";"--";file] in
        if String.trim oid = expected then Ok () else Error ("wrong pinned blob: " ^ file)
    | Error _ -> Error ("required local blob unavailable: " ^ revision ^ ":src/" ^ file)
  in
  let* () = blob "classifier.ml" "8cc546b31518d7331e3bc4cb5dbb8112eb998a2a" in
  let* () = blob "eval.ml" "559379cdeb88e83960ad6f1e744c8b5a75d6c3dd" in
  let* () = blob "store.ml" "f0c53e626b460b154df4401f21e78e1209f164d1" in
  Printf.printf "cap=%s\n" revision;
  Ok ()

let parity ~env dir =
  copy "test/eval_consumer/parity.ml" (dir / "parity.ml");
  let dune_file = dir / "dune" in
  write dune_file (read dune_file ^ {|
(library
 (name classifier)
 (modules classifier)
 (libraries yojson))
(executable
 (name parity)
 (modules parity eval store)
 (libraries classifier bp3.taste yojson sqlite3 unix))
|});
  let* _ = dune ~env dir "build" ["parity.exe"] in
  run ~env dir ["./_build/default/parity.exe"]

let workflow ~env dir =
  copy "test/eval_consumer/workflow.ml" (dir / "workflow.ml");
  let file = dir / "dune" in
  write file (read file ^ {|
(executable
 (name workflow)
 (modules workflow)
 (libraries memo classifier bp3.taste yojson sqlite3 unix))
|});
  let* _ = dune ~env dir "build" ["workflow.exe"] in
  let phase name = run ~env dir ["./_build/default/workflow.exe";name] in
  let* first = phase "create" in
  let* second = phase "restart" in
  if first <> "memo: captured=1 initial=3 flagged=1 split=2 sibling=unchanged\n" ||
     second <> {|restart: events=1 items=5 current=4 runs=5 receipts=5 reviews=4 open=0
offline: fixed-1 vs candidate-1 total=4 improved=1 still_passing=3 unchanged_store=true
Classifier.preview: lifts->gym bp3->project bp3->project unknown->unmatched deliveries=0
memo-workflow=ok
|} then Error "missing or inconsistent installed memo proof"
  else (print_string first;print_string second;Ok ())
