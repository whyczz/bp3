(* All subprocesses run synchronously, outside the launching Dune workspace. *)
let ( / ) = Filename.concat
let ( let* ) = Result.bind
let read path = In_channel.with_open_bin path In_channel.input_all
let write path data = Out_channel.with_open_bin path (fun ch -> output_string ch data)

let rec copy src dst =
  match (Unix.lstat src).st_kind with
  | Unix.S_REG -> write dst (read src)
  | Unix.S_DIR ->
      Unix.mkdir dst 0o700;
      Sys.readdir src |> Array.iter (fun name -> copy (src / name) (dst / name))
  | _ -> failwith ("unsupported source: " ^ src)

let rec remove path =
  match (Unix.lstat path).st_kind with
  | Unix.S_DIR ->
      Sys.readdir path |> Array.iter (fun name -> remove (path / name));
      Unix.rmdir path
  | _ -> Unix.unlink path

let stage name f =
  let result =
    try f () with
    | Sys_error msg | Failure msg -> Error msg
    | Unix.Unix_error (e, op, _) -> Error (op ^ ": " ^ Unix.error_message e)
  in
  match result with
  | Error msg -> Error (name ^ ": " ^ msg)
  | Ok value -> Printf.printf "stage=%s ok\n%!" name; Ok value

let with_root f =
  let root = Filename.temp_dir "eval-consumer-" "" in
  Fun.protect ~finally:(fun () -> remove root) (fun () -> f (Unix.realpath root))

let tool_dir tool =
  Sys.getenv_opt "PATH" |> Option.value ~default:"" |> String.split_on_char ':'
  |> List.find_opt (fun dir ->
       not (Filename.is_relative dir) && Sys.file_exists (dir / tool))
  |> function Some dir -> dir | None -> failwith ("missing " ^ tool)

let environment root =
  let path = [tool_dir "ocamlc"; tool_dir "dune"; "/usr/bin"; "/bin"] in
  let sdk = "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" in
  let sdkroot = if Sys.file_exists sdk then Some sdk else Sys.getenv_opt "SDKROOT" in
  ["PATH=" ^ String.concat ":" path; "HOME=" ^ root; "TMPDIR=" ^ root; "LC_ALL=C"]
  @ (match sdkroot with None -> [] | Some dir -> ["SDKROOT=" ^ dir])

(* Keep stdout (including source blobs) distinct from diagnostics. *)
let run ?(capture = `Stdout) ?(input=Unix.stdin) ?(expected=0) ~env cwd argv =
  let stdout = cwd / ".stdout" and stderr = cwd / ".stderr" in
  let spawn out err =
    let previous = Sys.getcwd () in
    Fun.protect ~finally:(fun () -> Sys.chdir previous) (fun () ->
      Sys.chdir cwd;
      Unix.create_process_env (List.hd argv) (Array.of_list argv) (Array.of_list env)
        input (Unix.descr_of_out_channel out) (Unix.descr_of_out_channel err))
  in
  let pid = Out_channel.with_open_bin stdout (fun out ->
    Out_channel.with_open_bin stderr (spawn out)) in
  match snd (Unix.waitpid [] pid) with
  | Unix.WEXITED n when n = expected -> Ok (read (match capture with `Stdout -> stdout | `Stderr -> stderr))
  | Unix.WEXITED _ -> Error (read stderr)
  | Unix.WSIGNALED n | Unix.WSTOPPED n -> failwith (Printf.sprintf "signal %d" n)

let dune ?capture ~env cwd command args =
  run ?capture ~env cwd ("dune" :: command :: "--root" :: cwd :: args)

let contains s part =
  try ignore (Str.search_forward (Str.regexp_string part) s 0); true
  with Not_found -> false
