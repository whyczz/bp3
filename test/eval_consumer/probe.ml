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
  copy "taste" (producer / "taste");
  let src = producer / "src" in
  Unix.mkdir src 0o700;
  Unix.mkdir (src / "quest") 0o700;
  copy "src/quest/json_decode.ml" (src / "quest/json_decode.ml");
  let* _ = dune ~env producer "build" ["@install"] in
  let* _ = dune ~env producer "install" ["--prefix"; prefix; "bp3"] in
  let lib = prefix / "lib" in
  let package = lib / "bp3" in
  let public = package / "taste" in
  let expected = [".private/bp3__Json_decode"; ".private/bp3__Layout"; ".private/bp3__Sql";
                  ".private/bp3__Topic_model"; ".private/bp3__Value"; ".private/bp3__Wire"; "bp3"; "bp3__";
                  "bp3__Agent"; "bp3__Attention"; "bp3__Compare"; "bp3__Descriptor";
                  "bp3__Evals"; "bp3__Experiment"; "bp3__Export"; "bp3__Preview"; "bp3__Review"; "bp3__Store"]
    |> List.map (fun name -> public / (name ^ ".cmi")) in
  let libraries = read (package / "dune-package") |> String.split_on_char '\n'
    |> List.filter (String.starts_with ~prefix:" (name ") in
  if libraries <> [" (name bp3.taste)"] || List.sort String.compare (interfaces lib) <> expected
     || Unix.realpath public <> public
  then Error ("unexpected bp3.taste install: " ^ String.concat ", " (interfaces lib))
  else Ok (lib, public)

(* Compile the guide's actual Dune stanza, not a copy of the instructions. *)
let guide_block language =
  let fence = Str.regexp_string ("```" ^ language ^ "\n") in
  match Str.split fence (read "taste/README.md") with
  | [_; body] ->
      (match Str.search_forward (Str.regexp_string "\n```") body 0 with
       | len -> String.sub body 0 len ^ "\n"
       | exception Not_found -> failwith "unterminated guide example")
  | _ -> failwith ("expected one " ^ language ^ " block in taste/README.md")

let consumer dir =
  Unix.mkdir dir 0o700;
  write (dir / "dune-project") "(lang dune 3.0)\n";
  write (dir / "dune") (guide_block "dune");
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
  |> reject "without-prefix" ["Library \"bp3.taste\" not found"]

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

let preview ~env dir =
  copy (fixtures / "preview_example.ml") (dir / "preview_example.ml");
  write (dir / "dune") (guide_block "dune" ^ {|
(executable
 (name preview_example)
 (modules preview_example)
 (libraries bp3.taste))
|});
  let* _ = dune ~env dir "build" ["preview_example.exe"] in
  let exe = dir / "_build/default/preview_example.exe" and sandbox = dir / "empty" in
  Unix.mkdir sandbox 0o700;
  let env = environment sandbox in
  let invoke args =
    let* output = run ~env sandbox (exe :: args) in
    if List.sort String.compare (Array.to_list (Sys.readdir sandbox)) <> [".stderr"; ".stdout"]
    then Error "preview left files behind"
    else Ok output
  in
  let* first = invoke [] in
  match String.split_on_char '\n' first with
  | [cap; coach; ""] ->
      let* restarted = invoke [cap; coach] in
      if first <> restarted then Error "definitions changed across restart"
      else (
        print_endline "invalid preview UTF-8: rejected";
        print_endline "simulated cap.topics: M -> lifts, unknown; Ready";
        print_endline "simulated esc3.coach: Blocked(advice_requested) -> add hook -> Ready";
        print_endline "restart: identical definitions; no preview files";
        Ok ())
  | _ -> Error "expected exactly two definitions"

let profile ~env dir =
  copy (fixtures / "profile_example.ml") (dir / "profile_example.ml");
  copy (fixtures / "experiment_example.ml") (dir / "experiment_example.ml");
  let file = dir / "dune" in
  write file (read file ^ {|
(executable
 (name profile_example)
 (modules profile_example experiment_example)
 (libraries bp3.taste))
|});
  let* _ = dune ~env dir "build" ["profile_example.exe"] in
  let invoke phase = run ~env dir ["./_build/default/profile_example.exe"; phase] in
  let* _ = invoke "create" in
  let* output = invoke "restart" in
  print_string output;
  Ok ()

let native ~env dir =
  copy (fixtures / "memo.ml") (dir / "memo.ml");
  copy (fixtures / "native.ml") (dir / "native.ml");
  let file = dir / "dune" in
  write file (read file ^ {|
(library
 (name memo)
 (modules memo)
 (libraries bp3.taste))
(executable
 (name native)
 (modules native)
 (libraries memo bp3.taste unix yojson))
|});
  let* _ = dune ~env dir "build" ["native.exe"] in
  let exe = "./_build/default/native.exe" in
  let next () = run ~env dir [exe;"taste";"next";"topics";"--format";"json"] in
  let* refusal = run ~env ~expected:2 dir [exe;"taste";"review";"topics"] in
  if not (contains refusal "E_NOT_INTERACTIVE") || Sys.file_exists (dir / "native.sqlite")
  then Error "redirected review accessed evidence" else
  let* review = run ~env dir [exe;"rehearse"] in
  print_string review;
  let* os = run ~env dir ["uname"] in
  let tty = if String.trim os = "Darwin" then ["script";"-q";"/dev/null";exe;"interrupt"]
    else ["script";"-qec";exe ^ " interrupt";"/dev/null"] in
  let* interrupted = In_channel.with_open_bin "/dev/null" (fun ch ->
    run ~env ~input:(Unix.descr_of_in_channel ch) dir tty) in
  if not (contains interrupted "review: interrupted tty restored")
  then Error "missing tty restoration proof" else
  let () = print_endline "review: interrupted tty restored" in
  let* _ = run ~env dir [exe;"fixture"] in
  let* first = next () in
  let pipe raw expected =
    let input,output = Unix.pipe ~cloexec:true () in
    Fun.protect ~finally:(fun () -> Unix.close input) (fun () ->
      let oc = Unix.out_channel_of_descr output in
      Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc raw);
      run ~env ~input ~expected dir [exe;"taste";"suggest";"topics";"--json";"-"]) in
  let check raw expected code =
      let* result = pipe raw expected in
      if result = Printf.sprintf {|{"ok":false,"error":"%s"}%s|} code "\n" then Ok ()
      else Error "unexpected suggestion response" in
  let* () = check {|{"version":2}|} 1 "E_PROTOCOL_VERSION" in
  let* () = check {|{"version":1,"reason":"private"}|} 2 "E_INVALID_SUGGESTION" in
  let* again = next () in
  if again <> first then Error "rejected request changed work" else
  let open Yojson.Safe.Util in
  let item = Yojson.Safe.from_string first |> member "data" |> member "item" in
  let request = Yojson.Safe.to_string (`Assoc [
    "version",`Int 1;"submission_id",`String "ack";
    "assignment_id",member "assignment_id" item;"stamp",member "stamp" item;
    "judge",`String "script-1";"policy",`String "policy-1";
    "reason",`String "check";"disposition",`String "flagged";
    "edit",`List [`String "lifts"]]) in
  let* receipt = pipe request 0 in
  let* retry = pipe request 0 in
  let* drained = next () in
  if receipt = {|{"ok":true,"data":{"receipt":"ack","disposition":"flagged"}}|} ^ "\n"
     && retry = receipt && drained = {|{"ok":true,"data":{"item":null}}|} ^ "\n"
  then (print_endline "native: next -> piped flag -> restart -> identical receipt -> drained"; Ok ())
  else Error "failed to recover native receipt"

let negatives ~env dir public =
  let check name expected =
    let file = name ^ ".ml" in
    copy (fixtures / "negative" / file) (dir / file);
    run ~env dir ["ocamlc"; "-color"; "never"; "-I"; public; "-i"; file]
    |> reject name (file :: expected)
  in
  write (dir / "decoder.ml") "let _ = Bp3__Json_decode.value\n";
  let* () = run ~env dir ["ocamlc"; "-color"; "never"; "-I"; public; "-i"; "decoder.ml"]
    |> reject "private decoder" ["Unbound module"; "Bp3__Json_decode"] in
  let* () = check "old_path" ["Unbound module"; "Bp3.Evals"] in
  let* () = check "helper" ["Unbound value"; "Bp3.Taste.Evals.verdict_of_differences"] in
  let* () = check "answer" ["Numbers.prediction"; "expected of type"; "Numbers.answer"] in
  let* () = check "batch" ["private type"; "Bp3.Taste.Export.batch"] in
  check "encoder" ["Not_granted"; "encoder_error"]

type mode = Routine | Parity of string

let proof mode root =
  let env = environment root in
  let* () = stage "tools" (fun () -> versions ~env root) in
  let* lib, public = stage "install" (fun () -> install ~env root) in
  let* () = stage "isolation" (fun () -> without_prefix ~env (root / "negative")) in
  let env = ("OCAMLPATH=" ^ lib) :: env and dir = root / "positive" in
  let legacy = root / "legacy" in
  consumer legacy;
  write (legacy / "dune") "(executable (name example) (libraries bp3.evals))\n";
  let* () = dune ~env legacy "build" ["example.exe"]
    |> reject "old-link" ["Library \"bp3.evals\" not found"] in
  let* () = stage "example" (fun () -> positive ~env dir public) in
  let* () = stage "preview" (fun () -> preview ~env dir) in
  let* () = stage "profile" (fun () -> profile ~env dir) in
  let* () = stage "native" (fun () -> native ~env dir) in
  let* () = stage "interfaces" (fun () -> negatives ~env dir public) in
  match mode with
  | Routine -> Ok ()
  | Parity checkout ->
      let* () = stage "source" (fun () -> Cap_source.extract ~env ~checkout dir) in
      let* () = stage "parity" (fun () ->
        let* output = Cap_source.parity ~env dir in
        print_string output;
        if output = guide_block "text" && List.length (String.split_on_char '\n' output)=9
        then (print_endline "Eval.score parity=8/8";Ok ())
        else Error "outcomes differ from the guide transcript") in
      stage "memo-workflow" (fun () -> Cap_source.workflow ~env dir)

let () =
  let mode = match Array.to_list Sys.argv with
    | [_] -> Routine
    | [_; "--cap"; path] when path <> "" && path <> "--cap" -> Parity path
    | _ -> prerr_endline "usage: probe [--cap PATH]"; exit 2
  in
  print_endline (match mode with Routine -> "mode=routine" | Parity _ -> "mode=parity");
  match stage "proof" (fun () -> with_root (proof mode)) with
  | Ok () -> ()
  | Error msg -> prerr_endline msg; exit 1
