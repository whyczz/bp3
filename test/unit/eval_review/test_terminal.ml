open OUnit2
open Bp3.Taste.Evals
open Bp3.Taste.Review

let zero = initial.summary
let key c = Char c
let keys s = List.map key (List.of_seq (String.to_seq s))
let contains text part =
  let n = String.length part in
  let rec find i =
    i + n <= String.length text && (String.sub text i n = part || find (i + 1))
  in
  assert_bool ("missing " ^ part ^ " in " ^ text) (find 0)

(* A typed counter editor. Its printable keys aren't review shortcuts. *)
let counter = {
  accept = (fun n -> Ok n);
  start = (fun o -> o.run.prediction);
  edit_key = (fun n -> function
    | Char ('q' | '?' | 'j') -> Continue (n + 1)
    | Enter -> Submit n
    | _ -> Invalid "bad\027key");
  preview = (fun o answer format ->
    let rejected = if format = Dpo then Some (string_of_int o.run.prediction) else None in
    Ok { prompt = "private\ninput"; preferred = string_of_int answer; rejected });
}

let view = {
  evidence = (fun o -> Printf.sprintf "private count %d" o.run.prediction);
  answer = string_of_int;
  draft = (fun n -> Printf.sprintf "%d [q/?/j] add" n);
}

let item =
  let run = { case_id = Case_id "c1"; run_id = Run_id "r1"; prediction = 2 } in
  { observation = { run; revision = Revision 3; answer = None }; grant = None }

let unexpected _ = assert_failure "unexpected callback"
let host = {
  load = (function First -> Ok (Some item) | _ -> unexpected ());
  replay_expected = unexpected;
  save_expected = (fun _ _ -> unexpected ());
}

let scripted width input =
  let remaining = ref input and screens = Queue.create () in
  let display text =
    String.split_on_char '\n' text |> List.iter (fun line ->
      assert_bool "width" (String.length line <= width);
      String.iter (fun c -> assert_bool "escaped" (' ' <= c && c <= '~')) line);
    Queue.add text screens;
    Ok ()
  in
  let read_key () =
    match !remaining with
    | [] -> Ok None
    | k :: ks -> remaining := ks; Ok (Some k)
  in
  { columns = (fun () -> width); display; read_key }, screens, remaining

let session io = { with_terminal = (fun use -> Ok (use io)) }
let drive host io = run ~host ~editor:counter ~view ~terminal:(session io)

let case_layout _ =
  List.iter (fun width ->
    let io, screens, remaining = scripted width (keys "eq?j" @ [Enter] @ keys "dy!") in
    let calls = Queue.create () in
    let load nav =
      Queue.add (Load nav) calls;
      match nav with First -> Ok (Some item) | Advance _ -> Ok None | _ -> unexpected ()
    in
    let save_expected stamp decision = Queue.add (Save_expected (stamp, decision)) calls; Ok () in
    assert_equal (Ok { zero with grades = 1 }) (drive { host with load; save_expected } io);
    let evidence = { prompt = "private\ninput"; preferred = "5"; rejected = Some "2" } in
    let stamp = stamp_of item.observation in
    assert_equal [Load First; Save_expected (stamp, Save (5, Some (Dpo, evidence)));
                  Load (Advance stamp.case_id)] (List.of_seq (Queue.to_seq calls));
    assert_equal [key '!'] !remaining;
    let browse = Queue.take screens in
    contains browse "\"c1\"/\"r1\"  rev 3";
    contains browse (if width < 80 then "pending\n\"private count 2\"" else "pending | \"private count 2\"");
    contains browse "[e] edit";
    contains browse "[?] help";
    List.iter (fun n -> contains (Queue.take screens) (string_of_int n ^ " [q/?/j] add")) [2;3;4;5];
    contains (Queue.take screens) "[d] Dpo";
    let confirm = Queue.take screens in
    List.iter (contains confirm) ["save + Dpo"; "private\\ninput"; "preferred: \"5\"";
                                  "rejected: \"2\""; "[Enter] cancel"];
    assert_bool "no display while waiting" (Queue.is_empty screens)) [40; 100]

let case_preview_boundaries _ =
  let confirm width prompt preferred =
    let preview _ _ _ = Ok { prompt; preferred; rejected = Some "r" } in
    let view = { view with evidence = (fun _ -> "n") } in
    let io, screens, _ = scripted width (keys "ad") in
    let result = run ~host ~editor:{ counter with preview } ~view ~terminal:(session io) in
    assert_equal (Ok zero) result;
    Queue.to_seq screens |> Seq.drop 2 |> List.of_seq |> function
    | [frame] -> frame
    | _ -> assert_failure "expected one confirmation frame"
  in
  List.iter (fun width ->
    let left = confirm width "x" "y | preferred: z" in
    let right = confirm width "x | preferred: y" "z" in
    assert_bool "different targets must look different" (left <> right);
    let tricky = "\" | preferred: \"\\\027\n" in
    let frame = confirm width tricky "z" in
    let joined = String.concat "" (String.split_on_char '\n' frame) in
    contains joined (Printf.sprintf "prompt: %S" tricky)) [100; 40; 7]

let case_modal _ =
  let io, screens, left = scripted 40 (keys "?qjs" @ [Esc] @ keys "ex" @ [Esc] @
    keys "ag?y?" @ [Enter] @ keys "yq!") in
  assert_equal (Ok zero) (drive host io);
  assert_equal [key '!'] !left;
  let frames = Array.of_seq (Queue.to_seq screens) in
  List.iter (fun i -> contains frames.(i) "close help") [1;2;3;4;11;12];
  contains frames.(7) "bad\\027key";
  contains frames.(10) "grade only";
  assert_equal frames.(10) frames.(13);
  assert_equal frames.(0) frames.(14);
  assert_equal frames.(0) frames.(15)

let case_untrusted _ =
  let label = String.make 133 'X' ^ "\027[2J\r\n\000\255\\END" in
  let view = { view with evidence = (fun _ -> label) } in
  let io, screens, _ = scripted 7 [] in
  assert_equal (Ok zero) (run ~host ~editor:counter ~view ~terminal:(session io));
  let joined = String.concat "" (String.split_on_char '\n' (Queue.take screens)) in
  contains joined (String.escaped label)

let case_scope _ =
  let check stage io host expected =
    let log = Queue.create () in
    let scoped resource use =
      Queue.add ("+" ^ resource) log;
      Fun.protect ~finally:(fun () -> Queue.add ("-" ^ resource) log) (fun () ->
        if stage = resource then Error Unavailable else use ())
    in
    let with_terminal use =
      if stage = "pipe" then Error Not_interactive else
      scoped "handler" (fun () -> scoped "mode" (fun () -> Ok (use io)))
    in
    let result =
      try Some (run ~host ~editor:counter ~view ~terminal:{ with_terminal })
      with Exit -> None
    in
    assert_equal expected result;
    let trace = match stage with
      | "pipe" -> [] | "handler" -> ["+handler"; "-handler"]
      | _ -> ["+handler"; "+mode"; "-mode"; "-handler"]
    in
    assert_equal trace (List.of_seq (Queue.to_seq log))
  in
  let io, _, _ = scripted 40 (keys "agy") in
  let refused = { host with load = unexpected } in
  check "pipe" io refused (Some (Error (Not_interactive, zero)));
  List.iter (fun stage -> check stage io refused (Some (Error (Unavailable, zero))))
    ["handler"; "mode"];
  let scripted_io text = let io, _, _ = scripted 40 (keys text) in io in
  check "EOF" (scripted_io "ag") host (Some (Ok zero));
  check "quit" (scripted_io "q") host (Some (Ok zero));
  let failed = Some (Error (Unavailable, zero)) in
  check "display" { io with display = (fun _ -> Error Unavailable); read_key = unexpected }
    host failed;
  check "read" { io with read_key = (fun () -> Error Unavailable) } host failed;
  check "save" io { host with save_expected = (fun _ _ -> Error Unavailable) } failed;
  check "exception" (scripted_io "r") { host with replay_expected = (fun _ -> raise Exit) } None;
  let load = function First -> Ok (Some item) | _ -> Error Busy in
  check "after save" (scripted_io "agy") { host with load; save_expected = (fun _ _ -> Ok ()) }
    (Some (Error (Busy, { zero with grades = 1 })))

let case_second_domain _ =
  let run_id = Run_id "text" and case_id = Case_id "word" in
  let observation = { run = { run_id; case_id; prediction = "plural" };
                      revision = Revision 0; answer = Some `Single } in
  let editor = {
    accept = (fun _ -> Ok `Many); start = (fun _ -> ());
    edit_key = (fun () -> function Char 'm' -> Submit `Many | _ -> Cancel);
    preview = (fun _ _ _ -> Error "no target");
  } in
  let view = {
    evidence = (fun o -> o.run.prediction);
    draft = (fun () -> "[m] many"); answer = (function `Many -> "many" | `Single -> "one");
  } in
  let host = {
    load = (function First -> Ok (Some { observation; grant = None }) | _ -> Ok None);
    replay_expected = unexpected;
    save_expected = (fun stamp decision ->
      assert_equal (stamp_of observation, Save (`Many, None)) (stamp, decision); Ok ());
  } in
  let io, screens, _ = scripted 40 (keys "emsgy") in
  assert_equal (Ok { zero with grades = 1 }) (run ~host ~editor ~view ~terminal:(session io));
  contains (Queue.take screens) "answer: \"one\"";
  contains (Queue.take screens) "[m] many";
  ignore (Queue.take screens);
  contains (Queue.take screens) "no target";
  contains (Queue.take screens) "answer: \"many\""

let () = run_test_tt_main ("terminal" >::: [
  "40 and 100 columns" >:: case_layout;
  "preview boundaries" >:: case_preview_boundaries;
  "help and cancellation" >:: case_modal;
  "escape and wrap" >:: case_untrusted;
  "scope" >:: case_scope;
  "native choices" >:: case_second_domain;
])
