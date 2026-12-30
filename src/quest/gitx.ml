(* gitx — process/git plumbing for bp3 q. No quest knowledge. *)
(* bp3 q — quest/node FSM CLI. Only writer of quest state. *)
let bp3_version = "0.77.0"

exception Verdict of (int * Yojson.Safe.t)

let json_str s = `String s
let err code facts guidance exit_code =
  raise (Verdict (exit_code, `Assoc [
    ("ok", `Bool false);
    ("error", `Assoc [
      ("code", json_str code);
      ("facts", facts);
      ("guidance", json_str guidance);
    ]);
  ]))

type cli_err = {
  ce_code : string;
  ce_facts : Yojson.Safe.t;
  ce_guidance : string;
  ce_exit : int;
}

let cli_error code facts guidance exit_code =
  Error { ce_code = code; ce_facts = facts; ce_guidance = guidance; ce_exit = exit_code }

let cli_usage msg =
  cli_error Names.e_usage (`Assoc [ ("detail", json_str msg) ]) ("Fix the call: " ^ msg) 2

let cli_not_found what name =
  cli_error Names.e_not_found (`Assoc [ (what, json_str name) ]) (what ^ " not found: " ^ name) 2

let unwrap_cli_result = function
  | Ok v -> v
  | Error (e : cli_err) -> err e.ce_code e.ce_facts e.ce_guidance e.ce_exit

let rec result_iter f = function
  | [] -> Ok ()
  | x :: rest ->
      (match f x with
       | Ok () -> result_iter f rest
       | Error _ as e -> e)

let usage msg = err Names.e_usage (`Assoc [("detail", json_str msg)]) ("Fix the call: " ^ msg) 2
let not_found what name =
  err Names.e_not_found (`Assoc [(what, json_str name)]) (what ^ " not found: " ^ name) 2

(* ---------- shell / git helpers ---------- *)
let safe_getcwd () = try Sys.getcwd () with Sys_error _ -> ""

let initial_root =
  match Db.getenv_opt "BP3_ROOT" with
  | Some r when r <> "" -> r
  | _ -> safe_getcwd ()

let root_ref = ref initial_root
let current_root () = !root_ref

let tmp_counter = ref 0
let tmp_path tag =
  incr tmp_counter;
  Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "bp3q-%d-%d-%s" (Unix.getpid ()) !tmp_counter tag)

let read_file_or path default =
  try
    let ic = open_in_bin path in
    Fun.protect
      ~finally:(fun () -> close_in_noerr ic)
      (fun () ->
        let n = in_channel_length ic in
        really_input_string ic n)
  with Sys_error _ | End_of_file -> default

let read_file_r abs_path : (string, cli_err) result =
  if not (Sys.file_exists abs_path) || Sys.is_directory abs_path then
    cli_not_found "file" abs_path
  else
    try
      let ic = open_in_bin abs_path in
      Fun.protect ~finally:(fun () -> close_in ic)
        (fun () -> Ok (really_input_string ic (in_channel_length ic)))
    with Sys_error m ->
      cli_error Names.e_io (`Assoc [ ("path", json_str abs_path) ])
        ("Failed to read " ^ abs_path ^ ": " ^ m) 1

(* env: "KEY=value" overrides for the child only; never putenv. *)
let child_env env =
  let key kv = match String.index_opt kv '=' with
    | Some i -> String.sub kv 0 (i + 1) | None -> kv in
  let keys = List.map key env in
  let inherited = Array.to_list (Unix.environment ())
    |> List.filter (fun kv -> not (List.mem (key kv) keys)) in
  Array.of_list (env @ inherited)

(* Exec args directly (no shell, no temp files). stdout is captured,
   stderr discarded unless [merge_stderr] is true (routed to the same pipe
   to avoid two-pipe deadlock), stdin fed from [input]. Exit codes match
   the old Sys.command path: n on exit, 255 on signal, 127 when exec fails. *)
let run_capture ?(env = []) ?(merge_stderr = false) ?input args =
  let null_out =
    if merge_stderr then None
    else Some (Unix.openfile "/dev/null" [Unix.O_WRONLY; Unix.O_CLOEXEC] 0) in
  let out_r, out_w = Unix.pipe ~cloexec:true () in
  let err_w = match null_out with Some fd -> fd | None -> out_w in
  let in_r, in_w = match input with
    | Some _ -> let r, w = Unix.pipe ~cloexec:true () in (r, Some w)
    | None -> (Unix.openfile "/dev/null" [Unix.O_RDONLY; Unix.O_CLOEXEC] 0, None) in
  let pid =
    try Some (Unix.create_process_env (List.hd args) (Array.of_list args)
                (child_env env) in_r out_w err_w)
    with Unix.Unix_error _ -> None in
  Unix.close in_r;
  Unix.close out_w;
  Option.iter Unix.close null_out;
  (match in_w, input, pid with
   | Some w, Some s, Some _ ->
       let prev = Sys.signal Sys.sigpipe Sys.Signal_ignore in
       let oc = Unix.out_channel_of_descr w in
       (try output_string oc s; flush oc with Sys_error _ -> ());
       close_out_noerr oc;
       Sys.set_signal Sys.sigpipe prev
   | Some w, _, _ -> Unix.close w
   | None, _, _ -> ());
  let ic = Unix.in_channel_of_descr out_r in
  let out = In_channel.input_all ic in
  close_in ic;
  let rec wait p =
    try snd (Unix.waitpid [] p) with Unix.Unix_error (Unix.EINTR, _, _) -> wait p in
  let code = match pid with
    | None -> 127
    | Some p -> (match wait p with Unix.WEXITED n -> n | _ -> 255) in
  (String.trim out, code)

let run_status ?env ?input args = snd (run_capture ?env ?input args)

(* ---------- Shared zero-shell dual-fd bounded-timeout subprocess runner ---------- *)

type timeout_stderr_mode = [ `Separate | `Merge | `Discard ]
type timeout_cap_mode = [ `Unbounded | `Truncate of int | `Abort of int ]
type timeout_outcome =
  [ `Ok of int * string * string
  | `Timeout
  | `Overflow of int
  | `Io_err of string
  | `Spawn_error of string
  | `Signaled of int
  | `Stopped of int ]

let rec waitpid_eintr pid =
  try snd (Unix.waitpid [] pid)
  with Unix.Unix_error (Unix.EINTR, _, _) -> waitpid_eintr pid

let kill_best_effort pid =
  try Unix.kill pid Sys.sigkill with Unix.Unix_error _ -> ()

let close_best_effort fd =
  try Unix.close fd with Unix.Unix_error _ -> ()

let with_cwd_opt cwd_opt f =
  match cwd_opt with
  | None -> f ()
  | Some cwd ->
      let orig = Sys.getcwd () in
      Unix.chdir cwd;
      Fun.protect
        ~finally:(fun () -> try Unix.chdir orig with Unix.Unix_error _ -> ())
        f

let build_child_env_kv ~overrides ~unset_keys =
  let key_of kv =
    match String.index_opt kv '=' with
    | Some i -> String.sub kv 0 i
    | None -> kv in
  let override_keys = List.map fst overrides in
  let inherited =
    Array.to_list (Unix.environment ())
    |> List.filter (fun kv ->
         let k = key_of kv in
         (not (List.mem k unset_keys)) && (not (List.mem k override_keys))) in
  let merged_overrides = List.map (fun (k, v) -> k ^ "=" ^ v) overrides in
  Array.of_list (merged_overrides @ inherited)

(* EOF need not mean exit: a child can close stdout before it hangs. *)
let rec wait_until_exit ~deadline ~tick_hb pid =
  match Unix.waitpid [ Unix.WNOHANG ] pid with
  | 0, _ ->
      tick_hb ();
      (match deadline with
       | Some dl ->
           let remaining = dl -. Clock.now () in
           if remaining <= 0. then (
             kill_best_effort pid;
             ignore (waitpid_eintr pid);
             None)
           else (
             Unix.sleepf (min 0.005 remaining);
             wait_until_exit ~deadline ~tick_hb pid)
       | None ->
           Unix.sleepf 0.005;
           wait_until_exit ~deadline ~tick_hb pid)
  | _, status -> Some status
  | exception Unix.Unix_error (Unix.EINTR, _, _) ->
      wait_until_exit ~deadline ~tick_hb pid

let run_argv_select
    ?cwd
    ?(overrides = [])
    ?(unset_keys = [])
    ~stderr_mode
    ~cap_mode
    ?timeout_s
    ?heartbeat
    argv : timeout_outcome =
  match argv with
  | [] -> `Spawn_error "empty command argv"
  | exe :: _ ->
      let argv_arr = Array.of_list argv in
      let env_arr = build_child_env_kv ~overrides ~unset_keys in
      let opened =
        try
          let null_in = Unix.openfile "/dev/null" [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 in
          let out_r, out_w =
            try Unix.pipe ~cloexec:true ()
            with Unix.Unix_error _ as ex -> close_best_effort null_in; raise ex in
          let err_fds =
            match stderr_mode with
            | `Merge -> `Merge
            | `Discard ->
                let null_err =
                  try Unix.openfile "/dev/null" [ Unix.O_WRONLY; Unix.O_CLOEXEC ] 0
                  with Unix.Unix_error _ as ex ->
                    close_best_effort null_in;
                    close_best_effort out_r;
                    close_best_effort out_w;
                    raise ex in
                `Discard null_err
            | `Separate ->
                let err_r, err_w =
                  try Unix.pipe ~cloexec:true ()
                  with Unix.Unix_error _ as ex ->
                    close_best_effort null_in;
                    close_best_effort out_r;
                    close_best_effort out_w;
                    raise ex in
                `Separate (err_r, err_w) in
          Ok (null_in, out_r, out_w, err_fds)
        with Unix.Unix_error (e, fn, _) ->
          Error (Printf.sprintf "failed to open pipes (%s: %s)" fn (Unix.error_message e)) in
      (match opened with
       | Error msg -> `Spawn_error msg
       | Ok (null_in, out_r, out_w, err_fds) ->
           let err_w =
             match err_fds with
             | `Merge -> out_w
             | `Discard null_err -> null_err
             | `Separate (_, ew) -> ew in
           let err_r_opt =
             match err_fds with
             | `Separate (er, _) -> Some er
             | `Merge | `Discard _ -> None in
           let spawn_res =
             try
               with_cwd_opt cwd (fun () ->
                 Ok (Unix.create_process_env exe argv_arr env_arr null_in out_w err_w))
             with
             | Unix.Unix_error (e, _, _) -> Error (Unix.error_message e)
             | Sys_error m -> Error m in
           close_best_effort null_in;
           close_best_effort out_w;
           (match err_fds with
            | `Merge -> ()
            | `Discard null_err -> close_best_effort null_err
            | `Separate (_, ew) -> close_best_effort ew);
           match spawn_res with
           | Error msg ->
               close_best_effort out_r;
               Option.iter close_best_effort err_r_opt;
               `Spawn_error msg
           | Ok pid ->
               let set_nb fd =
                 try Unix.set_nonblock fd with Unix.Unix_error _ -> () in
               set_nb out_r;
               Option.iter set_nb err_r_opt;
               let out_buf = Buffer.create 4096 in
               let err_buf = Buffer.create 1024 in
               let chunk = Bytes.create 4096 in
               let start = Clock.now () in
               let deadline = Option.map (fun t -> start +. t) timeout_s in
               let hb =
                 match heartbeat with
                 | Some (iv, emit) when Float.is_finite iv && iv > 0.0 -> Some (iv, emit)
                 | _ -> None in
               let next_hb = ref (Option.map (fun (iv, _) -> start +. iv) hb) in
               let tick_hb () =
                 match hb, !next_hb with
                 | Some (iv, emit), Some nxt ->
                     let now = Clock.now () in
                     if now >= nxt then begin
                       emit (Float.max 0.0 (now -. start));
                       let rec advance t = if t <= now then advance (t +. iv) else t in
                       next_hb := Some (advance (nxt +. iv))
                     end
                 | _ -> () in
               let out_open = ref true in
               let err_open = ref (err_r_opt <> None) in
               let close_all_readers () =
                 if !out_open then (close_best_effort out_r; out_open := false);
                 (match err_r_opt with
                  | Some er when !err_open -> close_best_effort er; err_open := false
                  | _ -> ()) in
               let append_capped buf n =
                 match cap_mode with
                 | `Unbounded ->
                     Buffer.add_subbytes buf chunk 0 n;
                     `Continue
                 | `Truncate max_b ->
                     let avail = max_b - Buffer.length buf in
                     if avail > 0 then Buffer.add_subbytes buf chunk 0 (min n avail);
                     `Continue
                 | `Abort max_b ->
                     if Buffer.length buf + n > max_b then `Overflow max_b
                     else (Buffer.add_subbytes buf chunk 0 n; `Continue) in
               let read_one fd is_out =
                 match
                   try `Read (Unix.read fd chunk 0 (Bytes.length chunk))
                   with
                   | Unix.Unix_error (Unix.EINTR, _, _) -> `Again
                   | Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK), _, _) -> `Again
                   | Unix.Unix_error (e, _, _) -> `Err (Unix.error_message e)
                 with
                 | `Again -> `Continue
                 | `Err m -> `Io_err m
                 | `Read 0 ->
                     close_best_effort fd;
                     if is_out then out_open := false else err_open := false;
                     `Continue
                 | `Read n ->
                     let buf = if is_out then out_buf else err_buf in
                     append_capped buf n in
               let select_wait_s () =
                 let now = Clock.now () in
                 match deadline, !next_hb with
                 | Some dl, Some nh -> Float.max 0.0 (Float.min (dl -. now) (nh -. now))
                 | Some dl, None -> Float.max 0.0 (dl -. now)
                 | None, Some nh -> Float.max 0.0 (nh -. now)
                 | None, None -> -1.0 in
               let deadline_expired () =
                 match deadline with
                 | Some dl -> Clock.now () >= dl
                 | None -> false in
               let rec drain () =
                 tick_hb ();
                 if deadline_expired () then `Timed_out
                 else
                   let fds =
                     (if !out_open then [ out_r ] else [])
                     @ (match err_r_opt with
                        | Some er when !err_open -> [ er ]
                        | _ -> []) in
                   match fds with
                   | [] -> `Eof
                   | _ ->
                       let wait_s = select_wait_s () in
                       match
                         try `Ready (Unix.select fds [] [] wait_s)
                         with
                         | Unix.Unix_error (Unix.EINTR, _, _) -> `Retry
                         | Unix.Unix_error (e, _, _) -> `Io_err (Unix.error_message e)
                       with
                       | `Retry -> drain ()
                       | `Io_err m -> `Io_err m
                       | `Ready ([], _, _) ->
                           tick_hb ();
                           if deadline_expired () then `Timed_out else drain ()
                       | `Ready (ready, _, _) ->
                           let rec step = function
                             | [] -> drain ()
                             | fd :: rest ->
                                 let is_out = (fd = out_r) in
                                 (match read_one fd is_out with
                                  | `Continue -> step rest
                                  | (`Overflow _ | `Io_err _) as stop -> stop) in
                           step ready in
               let outcome = Fun.protect ~finally:close_all_readers drain in
               match outcome with
               | `Timed_out ->
                   kill_best_effort pid;
                   ignore (waitpid_eintr pid);
                   `Timeout
               | `Overflow max_b ->
                   kill_best_effort pid;
                   ignore (waitpid_eintr pid);
                   `Overflow max_b
               | `Io_err m ->
                   kill_best_effort pid;
                   ignore (waitpid_eintr pid);
                   `Io_err m
               | `Eof ->
                   (match wait_until_exit ~deadline ~tick_hb pid with
                    | None -> `Timeout
                    | Some (Unix.WEXITED code) ->
                        `Ok (code, Buffer.contents out_buf, Buffer.contents err_buf)
                    | Some (Unix.WSIGNALED s) -> `Signaled s
                    | Some (Unix.WSTOPPED s) -> `Stopped s))

let run_argv_timeout
    ?cwd
    ?overrides
    ?unset_keys
    ~stderr_mode
    ~cap_mode
    ~timeout_s
    argv : timeout_outcome =
  run_argv_select ?cwd ?overrides ?unset_keys ~stderr_mode ~cap_mode ~timeout_s argv

let git args = "git" :: "-C" :: !root_ref :: args
let git_out ?env ?input args = run_capture ?env ?input (git args)
let git_ok args = run_status (git args) = 0

(* Cache common dir for the current root; set_root clears it when
   bp3 q hooks retargets onto payload.cwd. *)
let common_dir_cache : string option option ref = ref None
let git_common_dir () =
  match !common_dir_cache with
  | Some v -> v
  | None ->
      let v = Git_discover.common_dir !root_ref in
      common_dir_cache := Some v; v

let cache_epoch = ref 0
let tip_cache : (string, string option) Hashtbl.t = Hashtbl.create 64
let show_cache : (string, string option) Hashtbl.t = Hashtbl.create 64
let invalidate_ref_caches () =
  incr cache_epoch;
  Hashtbl.clear tip_cache;
  Hashtbl.clear show_cache

(* Hook notified whenever set_root retargets onto another repo root. *)
let root_change_hook : (unit -> unit) ref = ref (fun () -> ())

(* Retarget git/store lookups onto another repo root (used by
   bp3 q hooks when a global hook runs with process cwd outside
   the target repo). Resets all root-bound caches. *)
let set_root dir =
  root_ref := dir;
  common_dir_cache := None;
  invalidate_ref_caches ();
  !root_change_hook ()

(* When invoked directly as the single installed binary without BP3_ROOT,
   resolve the enclosing git repo toplevel so subdirectory calls work
   identically to the retired bash wrapper's target_root. *)
let resolve_git_root () =
  match Db.getenv_opt "BP3_ROOT" with
  | Some r when r <> "" -> ()
  | _ ->
      let cwd = Sys.getcwd () in
      (match Git_discover.toplevel cwd with
       | Some top -> set_root top
       | None -> ())

let git_show ref_ path =
  let key = ref_ ^ ":" ^ path in
  match Hashtbl.find_opt show_cache key with
  | Some v -> v
  | None ->
      let out, code = git_out ["show"; key] in
      let v = if code = 0 then Some out else None in
      Hashtbl.replace show_cache key v; v

let has_rev_expr_chars s =
  String.contains s '~' || String.contains s '^' || String.contains s ':'
  || Util.contains_sub s "@{"

let resolve_commit_fast ~root refname =
  if has_rev_expr_chars refname then `Fallback
  else
  match Git_discover.discover root with
  | None -> `Fallback
  | Some info ->
      if refname = "HEAD" then
        (match Git_discover.read_head info with
         | Some (Git_discover.Branch (_, Some sha))
         | Some (Git_discover.Detached sha) -> `Resolved (Some sha)
         | Some (Git_discover.Branch (_, None)) -> `Resolved None
         | None -> `Fallback)
      else if String.starts_with ~prefix:"refs/heads/" refname
              || String.starts_with ~prefix:"refs/remotes/" refname then
        (match Git_discover.resolve_ref info refname with
         | Some sha -> `Resolved (Some sha)
         | None ->
             if Sys.file_exists (Filename.concat info.common_dir "reftable") then `Fallback
             else `Resolved None)
      else `Fallback

let ref_tip refname =
  match Hashtbl.find_opt tip_cache refname with
  | Some v -> v
  | None ->
      let v =
        match resolve_commit_fast ~root:!root_ref refname with
        | `Resolved opt -> opt
        | `Fallback ->
            let out, code = git_out ["rev-parse"; "--verify"; "-q"; refname ^ "^{commit}"] in
            if code = 0 && out <> "" then Some out else None
      in
      Hashtbl.replace tip_cache refname v; v

let resolve_commit sha = ref_tip sha

let worktree_dirty () =
  let out, _ = git_out ["status"; "--porcelain"] in
  String.trim out <> ""

let head_sha_r () =
  match ref_tip "HEAD" with
  | Some s -> Ok s
  | None -> cli_usage "repository has no HEAD commit"

let head_sha () = unwrap_cli_result (head_sha_r ())

let is_ancestor a b = git_ok ["merge-base"; "--is-ancestor"; a; b]

(* Repo mode (dogfood.3): derived from the repo, never passed
   as a flag. self = bp3 is the product (its engine source and
   its tool script are both tracked here); host = bp3 is a tool
   in a repo that carries neither. Flags lie; derivation cannot. *)
let repo_mode () =
  match Git_discover.discover !root_ref with
  | Some info -> Db.detect_mode_fs info.Git_discover.toplevel
  | None -> "host"

let mode_flag_usage =
  "mode is derived from the repo (tracked src/quest + bin/bp3), \
   never passed as a flag: --mode"

let now_ts () =
  let t = Unix.gmtime (Clock.time ()) in
  Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02dZ"
    (t.Unix.tm_year + 1900) (t.Unix.tm_mon + 1) t.Unix.tm_mday
    t.Unix.tm_hour t.Unix.tm_min t.Unix.tm_sec

(* The version guard (guard.1). Every state write runs it first:
   Store.with_repo_write and Release_io / Worktree branch updates run it.
   Main sets it to the newer-MAJOR refusal; default (unit tests) is a no-op. *)
let write_guard : (unit -> unit) ref = ref (fun () -> ())