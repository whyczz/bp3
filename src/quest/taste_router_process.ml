(* Separate bounded pipes, one deadline including exit, no terminal.
   A new session lets us stop descendants holding a pipe open too. *)
open Gitx
open Syntax.Result_syntax
open Taste_router_wire

let with_cancellation ?(extra_signals=[]) f =
  let canceled = ref false in
  let rec install = function
    | [] -> f (fun () -> !canceled)
    | signal :: rest ->
        let old = Sys.signal signal (Sys.Signal_handle (fun _ -> canceled := true)) in
        Fun.protect ~finally:(fun () -> Sys.set_signal signal old) (fun () -> install rest)
  in install (Sys.sigint :: Sys.sigterm :: Sys.sighup :: Sys.sigquit :: extra_signals)

let pipe f =
  let r,w = Unix.pipe ~cloexec:true () in
  Fun.protect ~finally:(fun () -> close_best_effort r; close_best_effort w) (fun () -> f r w)

let child executable query out err =
  try
    ignore (Unix.setsid ());
    let input = Unix.openfile "/dev/null" [Unix.O_RDONLY; Unix.O_CLOEXEC] 0 in
    Unix.dup2 input Unix.stdin;
    Unix.dup2 out Unix.stdout;
    Unix.dup2 err Unix.stderr;
    Unix.execv executable (Array.of_list (executable :: argv query))
  with Unix.Unix_error _ | Sys_error _ -> Unix._exit 127

let collect ~canceled ~deadline pid out err =
  let data = Buffer.create 4096 and chunk = Bytes.create 8192 in
  let rec loop fds stderr_size =
    let remaining = deadline -. Unix.gettimeofday () in
    if remaining <= 0. then failure Names.e_timeout
    else if canceled () then failure Names.e_provider_failed
    else match fds with
    | [] ->
        (match Unix.waitpid [Unix.WNOHANG] pid with
         | 0, _ -> Unix.sleepf (min remaining 0.01); loop [] stderr_size
         | _, status -> Ok (status, Buffer.contents data)
         | exception Unix.Unix_error (Unix.EINTR,_,_) -> loop [] stderr_size)
    | _ ->
        match Unix.select fds [] [] (min remaining 0.05) with
        | ready,_,_ -> read fds stderr_size ready
        | exception Unix.Unix_error (Unix.EINTR,_,_) -> loop fds stderr_size
  and read fds stderr_size = function
    | [] -> loop fds stderr_size
    | fd :: rest ->
        let n = Unix.read fd chunk 0 (Bytes.length chunk) in
        if n = 0 then read (List.filter ((<>) fd) fds) stderr_size rest
        else if Unix.gettimeofday () >= deadline then failure Names.e_timeout
        else if fd = err then
          if stderr_size + n > 65536 then failure Names.e_invalid_response
          else read fds (stderr_size+n) rest
        else if Buffer.length data + n > 1048576 then failure Names.e_invalid_response
        else (Buffer.add_subbytes data chunk 0 n; read fds stderr_size rest)
  in loop [out;err] 0

let invoke ~canceled ~verify query =
  try
    let* status, raw = pipe (fun out out_w -> pipe (fun err err_w ->
      let* executable = verify () in
      if canceled () then failure Names.e_provider_failed else
      let deadline = Unix.gettimeofday () +. 5. in
      match Unix.fork () with
      | 0 -> child executable query out_w err_w
      | pid ->
          let reaped = ref false in
          Fun.protect ~finally:(fun () ->
            kill_best_effort (-pid);
            if not !reaped then (kill_best_effort pid; ignore (waitpid_eintr pid)))
            (fun () ->
              Unix.close out_w; Unix.close err_w;
              let+ result = collect ~canceled ~deadline pid out err in
              reaped := true;
              result))) in
    decode query status raw
  with Unix.Unix_error _ | Sys_error _ -> failure Names.e_provider_failed
