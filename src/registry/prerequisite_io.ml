(* Live checks run only for an explicit q check --probe. Book data selects a
   read operation, never an executable path, free-form arguments or a shell. *)
open Quest_spec

(* First-key lookup must not turn conflicting statuses into a green check. *)
let rec unambiguous = function
  | `Assoc fields as obj ->
      Result.is_ok (Json_decode.check_no_dup_keys ~scope:"response" obj)
      && List.for_all (fun (_, v) -> unambiguous v) fields
  | `List items -> List.for_all unambiguous items
  | _ -> true

let tool_list_ok obj =
  Json_decode.assoc_opt "ok" obj = Some (`Bool true)
  && (match Json_decode.assoc_opt "tools" obj with Some (`List _) -> true | _ -> false)

let healthy stdout =
  match Tool.validate_probe_response ~exit_code:0 ~stdout with
  | Error _ -> false
  | Ok (_, data) ->
      Result.is_ok (Tool.validate_health_data data)
      && (match Json_decode.assoc_opt "status" data with
          | Some (`String ("ok" | "healthy")) -> true
          | _ -> false)

let valid_response probe stdout =
  match Yojson.Safe.from_string stdout with
  | exception Yojson.Json_error _ -> false
  | obj ->
      unambiguous obj
      && (match probe with Tool_list -> tool_list_ok obj | Tool_health _ -> healthy stdout)

let registered_binary name =
  let open Syntax.Result_syntax in
  let* repos = Tool_io.list_repos_readonly () in
  let* tool = Tool_io.lookup_registered_tool ~repos name in
  Ok (Registry_io.canonical_bin_path ~root:tool.lt_root ~bin:tool.lt_bin)

let check ~path prerequisites =
  let dirs =
    Option.value path ~default:"" |> String.split_on_char ':'
    |> List.filter (fun dir -> dir <> "" && not (Filename.is_relative dir)) in
  let installed_bp3 () =
    dirs |> List.map (fun dir -> Filename.concat dir "bp3")
    |> List.find_opt Tool_io.is_executable in
  let run { probe; remediation } =
    let name, binary, args =
      match probe with
      | Tool_list ->
          "bp3", installed_bp3 (), [ "tool"; "list"; "--format"; "json" ]
      | Tool_health name ->
          name, Result.to_option (registered_binary name), [ "health" ] in
    let command = String.concat " " (name :: args) in
    let fail rule reason =
      Some (Chapter.mk ~evidence:command Scope ("prerequisite." ^ rule) Major
              (Printf.sprintf "%s: %s. %s" command reason remediation)) in
    match binary with
    | Some exe when not (Filename.is_relative exe) && Tool_io.is_executable exe ->
        (match Gitx.run_argv_timeout ~timeout_s:5.0 ~stderr_mode:`Discard
                 ~cap_mode:(`Abort 1_048_576)
                 ~overrides:[ "PATH", String.concat ":" dirs ]
                 ~unset_keys:[ "BP3_Q_BIN"; "BP3_SELF_ROOT"; "BP3_ROOT" ] (exe :: args) with
         | `Ok (0, stdout, _) when valid_response probe stdout -> None
         | `Ok (0, _, _) -> fail "failed" "unhealthy or invalid response"
         | `Ok (code, _, _) -> fail "failed" (Printf.sprintf "exit %d" code)
         | `Timeout -> fail "timeout" "timed out after 5s"
         | `Overflow _ -> fail "failed" "response exceeded 1 MiB"
         | `Spawn_error _ -> fail "missing" "could not start CLI"
         | `Io_err _ | `Signaled _ | `Stopped _ -> fail "failed" "probe interrupted")
    | _ -> fail "missing" "CLI unavailable or not registered" in
  List.filter_map run prerequisites
