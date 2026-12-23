(* Standalone child only; run under a disposable tty, never in runtest. *)
open Bp3.Taste.Evals
open Bp3.Taste.Review

let read_key () =
  match input_char stdin with
  | '\r' | '\n' -> Ok (Some Enter)
  | '\027' -> Ok (Some Esc)
  | '\008' | '\127' -> Ok (Some Backspace)
  | '\004' | exception End_of_file -> Ok None
  | c -> Ok (Some (Char c))

let with_handler handler use =
  let previous = Sys.signal Sys.sigint (Sys.Signal_handle handler) in
  Fun.protect ~finally:(fun () -> Sys.set_signal Sys.sigint previous) use

let terminal ~columns ~after_display =
  let display text = prerr_endline text; after_display (); Ok () in
  let with_terminal use =
    if not (Unix.isatty Unix.stdin && Unix.isatty Unix.stderr) then Error Not_interactive
    else
      with_handler (fun _ -> raise Sys.Break) (fun () ->
        let saved = Unix.tcgetattr Unix.stdin in
        let set = Unix.tcsetattr Unix.stdin Unix.TCSANOW in
        Fun.protect ~finally:(fun () -> set saved) (fun () ->
          set { saved with c_icanon = false; c_echo = false; c_echonl = false;
                           c_isig = true; c_vmin = 1; c_vtime = 0 };
          Ok (use { columns; display; read_key })))
  in
  { with_terminal }

let probe terminal =
  let unexpected _ = failwith "unexpected callback" in
  let run_id = Run_id "r1" and case_id = Case_id "c1" in
  let observation = { run = { case_id; run_id; prediction = "synthetic" };
                      revision = Revision 0; answer = None } in
  let host = {
    load = (fun _ -> Ok (Some { observation; grant = None }));
    save_expected = unexpected; replay_expected = unexpected;
  } in
  let editor = { start = unexpected; accept = unexpected; edit_key = unexpected;
                 preview = unexpected } in
  let view = { evidence = (fun o -> o.run.prediction); answer = unexpected; draft = unexpected } in
  run ~host ~editor ~view ~terminal

let () =
  let columns () = 40 in
  if not (Unix.isatty Unix.stdin && Unix.isatty Unix.stderr) then (
    let result = probe (terminal ~columns ~after_display:(fun () -> failwith "displayed")) in
    if result <> Error (Not_interactive, initial.summary) then failwith "expected refusal";
    prerr_endline "OK: Not_interactive")
  else
    let before = Unix.tcgetattr Unix.stdin in
    let interrupt () = Unix.kill (Unix.getpid ()) Sys.sigint in
    let after_display () =
      let mode = Unix.tcgetattr Unix.stdin in
      if mode.c_icanon || mode.c_echo then failwith "mode not acquired";
      interrupt ();
      failwith "interrupt not handled"
    in
    let sentinel = ref 0 in
    with_handler (fun _ -> incr sentinel) (fun () ->
      (try ignore (probe (terminal ~columns ~after_display)); failwith "missing break"
       with Sys.Break -> ());
      if before <> Unix.tcgetattr Unix.stdin then failwith "settings changed";
      if !sentinel <> 0 then failwith "sentinel called during review";
      interrupt ();
      if !sentinel <> 1 then failwith "sentinel not restored");
    prerr_endline "OK: SIGINT, tty settings and sentinel restored"
