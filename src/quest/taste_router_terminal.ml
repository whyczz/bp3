(* Keep the caller's foreground process group intact. Give the native host
   a separate controlling PTY, so even a crash mid-job-control cannot strand
   the caller behind a dead foreground group. bp3 reads only confirmation. *)
open Gitx
open Syntax.Result_syntax

let failed () =
  cli_error Names.e_provider_failed (`Assoc []) "Native review interrupted or failed." 1

let confirm ~canceled target =
  Printf.printf "Open native review for %s? [y/N] %!" target;
  let byte = Bytes.create 1 in
  let rec read answer =
    if canceled () then failed ()
    else match Unix.select [Unix.stdin] [] [] 0.1 with
    | [],_,_ -> read answer
    | _ ->
        (match Unix.read Unix.stdin byte 0 1 with
         | 0 -> Ok false
         | _ ->
             match Bytes.get byte 0 with
             | '\n' -> Ok (answer = "y" || answer = "yes")
             | c -> read (if String.length answer > 3 then answer
                          else answer ^ String.make 1 (Char.lowercase_ascii c)))
    | exception Unix.Unix_error (Unix.EINTR,_,_) -> read answer
  in read ""

let delegate ~canceled executable local =
  (* BSD script takes an argv, not shell text. Quiet, no key logging,
     no transcript: the sole output file is the system null device. *)
  let pty = "/usr/bin/script" in
  let args = [|pty; "-q"; "/dev/null"; executable; "taste"; "review"; local|] in
  let pid = Unix.create_process pty args Unix.stdin Unix.stdout Unix.stdout in
  let reaped = ref false in
  let rec wait () =
    if canceled () then failed ()
    else match Unix.waitpid [Unix.WNOHANG; Unix.WUNTRACED] pid with
    | 0, _ -> Unix.sleepf 0.025; wait ()
    | _, Unix.WSTOPPED _ -> failed ()
    | _, status ->
        reaped := true;
        if status = Unix.WEXITED 0 && not (canceled ()) then Ok () else failed ()
    | exception Unix.Unix_error (Unix.EINTR,_,_) -> wait () in
  Fun.protect ~finally:(fun () ->
    if not !reaped then (kill_best_effort pid; ignore (waitpid_eintr pid))) wait

(* Unix.terminal_io omits flags such as ONLCR. POSIX stty -g supplies
   the native round-trip representation, never shell input. *)
let system_output path arg =
  let ic = Unix.open_process_args_in path [|path;arg|] in
  let output = try Ok (String.trim (In_channel.input_all ic))
    with Sys_error _ -> failed () in
  if Unix.close_process_in ic = Unix.WEXITED 0 then output else failed ()

let restore saved =
  let mask = Unix.sigprocmask Unix.SIG_BLOCK
    [Sys.sigint; Sys.sigterm; Sys.sighup; Sys.sigquit; Sys.sigtstp; Sys.sigttou] in
  Fun.protect ~finally:(fun () -> ignore (Unix.sigprocmask Unix.SIG_SETMASK mask))
    (fun () ->
      let* _ = system_output "/bin/stty" saved in
      (* Discard any unconsumed review input. Darwin may set PENDIN
         when returning from raw mode, so reapply the original flags. *)
      Unix.tcflush Unix.stdin Unix.TCIFLUSH;
      system_output "/bin/stty" saved)

let review ~verify name local =
  if not (Unix.isatty Unix.stdin && Db.stdout_is_tty ()) then
    cli_error Names.e_not_interactive (`Assoc []) "Review requires terminal input and output." 2
  else
    try Taste_router_process.with_cancellation ~extra_signals:[Sys.sigtstp] (fun canceled ->
      let* approved = verify () in
      let* os = system_output "/usr/bin/uname" "-s" in
      if os <> "Darwin" then failed () else
      let* yes = confirm ~canceled (name ^ "." ^ local) in
      if not yes then Ok () else
      let* saved = system_output "/bin/stty" "-g" in
      let* executable = verify () in
      if approved <> executable then Taste_router_target.unbound ()
      else if canceled () then failed ()
      else
        let restored = ref false in
        let result = Fun.protect
          ~finally:(fun () -> restored := Result.is_ok (restore saved))
          (fun () -> delegate ~canceled executable local) in
        if !restored then result else failed ())
    with
    | Unix.Unix_error _ | Sys_error _
    | Fun.Finally_raised (Unix.Unix_error _ | Sys_error _) -> failed ()
