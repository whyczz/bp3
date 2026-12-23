(* Keep the caller's foreground process group. During review only the
   native program reads the tty. In particular do not buffer past "yes". *)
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
  let args = [|executable; "taste"; "review"; local|] in
  let pid = Unix.create_process executable args Unix.stdin Unix.stdout Unix.stdout in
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
let stty arg =
  let path = "/bin/stty" in
  let ic = Unix.open_process_args_in path [|path;arg|] in
  Fun.protect ~finally:(fun () ->
    if Unix.close_process_in ic <> Unix.WEXITED 0 then raise (Sys_error "stty"))
    (fun () -> String.trim (In_channel.input_all ic))

let restore saved =
  let mask = Unix.sigprocmask Unix.SIG_BLOCK
    [Sys.sigint; Sys.sigterm; Sys.sighup; Sys.sigquit; Sys.sigtstp] in
  Fun.protect ~finally:(fun () -> ignore (Unix.sigprocmask Unix.SIG_SETMASK mask))
    (fun () -> ignore (stty saved))

let review ~verify name local =
  if not (Unix.isatty Unix.stdin && Db.stdout_is_tty ()) then
    cli_error Names.e_not_interactive (`Assoc []) "Review requires terminal input and output." 2
  else
    try Taste_router_process.with_cancellation ~extra_signals:[Sys.sigtstp] (fun canceled ->
      let saved = stty "-g" in
      Fun.protect ~finally:(fun () -> restore saved)
        (fun () ->
          let* approved = verify () in
          let* yes = confirm ~canceled (name ^ "." ^ local) in
          if not yes then Ok () else
          let* executable = verify () in
          if approved <> executable then Taste_router_target.unbound ()
          else if canceled () then failed ()
          else delegate ~canceled executable local))
    with
    | Unix.Unix_error _ | Sys_error _
    | Fun.Finally_raised (Unix.Unix_error _ | Sys_error _) -> failed ()
