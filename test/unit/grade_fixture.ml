(* Shared OCaml test helper for real-git mini-repos + verified grade evidence packets
   (in-process OCaml twin of test/grade-evidence.sh using Bp3_cli.run_captured). *)
open Yojson.Safe.Util

let rec mkdir_p path =
  if path = "" || path = "/" || path = "." then ()
  else if not (Sys.file_exists path) then begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let write_file path content =
  mkdir_p (Filename.dirname path);
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc content)

let read_file path =
  let ic = open_in_bin path in
  Fun.protect ~finally:(fun () -> close_in ic) (fun () ->
    really_input_string ic (in_channel_length ic))

let first_line s =
  match String.index_opt s '\n' with
  | Some i -> String.sub s 0 i
  | None -> s

let run_git dir args =
  let out, rc = Gitx.run_capture ("git" :: "-C" :: dir :: args) in
  if rc <> 0 then
    failwith (Printf.sprintf "git %s failed (rc=%d): %s" (String.concat " " args) rc out);
  String.trim out

let git_commit_all dir msg =
  ignore (run_git dir [ "add"; "-A" ]);
  ignore (run_git dir [ "commit"; "-qm"; msg; "--allow-empty" ]);
  run_git dir [ "rev-parse"; "HEAD" ]

let write_policy ?(repo_name = "fx") ?(gate = "true") dir =
  write_file (Filename.concat dir "backpack.json")
    (Printf.sprintf
       {|{"version":1,"repo":%S,"lifecycle":"alpha","execution":{"gate":%S}}|}
       repo_name gate ^ "\n");
  if gate = "./fixture-gate" then begin
    let fg = Filename.concat dir "fixture-gate" in
    write_file fg "#!/bin/sh\ngrep -qx pass gate.input\n";
    Unix.chmod fg 0o755;
    write_file (Filename.concat dir "gate.input") "pass\n"
  end

let init_git_repo ?(max_cycles = 1) ?(repo_name = "fx") ?(gate = "true") dir =
  mkdir_p (Filename.concat dir "plans");
  ignore (run_git dir [ "init"; "-q"; "-b"; "master" ]);
  ignore (run_git dir [ "config"; "user.email"; "t@t.t" ]);
  ignore (run_git dir [ "config"; "user.name"; "t" ]);
  write_file (Filename.concat dir "plans/default.yaml")
    (Printf.sprintf "goal_type: default\nmax_cycles: %d\ngrade:\n  required: true\n" max_cycles);
  write_file (Filename.concat dir "plans/manual.yaml")
    (Printf.sprintf "goal_type: manual\nmax_cycles: %d\ngrade:\n  required: true\nland: manual\n" max_cycles);
  write_policy ~repo_name ~gate dir;
  git_commit_all dir "base"

let owner_of_rule r =
  if String.starts_with ~prefix:"craft." r then "craft"
  else if String.starts_with ~prefix:"red-chair." r then "red-chair"
  else "correctness"

let build_packet ~binding ~verdict ~verify_fail ~mechanical ~rules =
  let dir = binding |> member "directory" |> to_string in
  let desk = binding |> member "desk" |> to_string in
  let binding_id = binding |> member "id" |> to_string in
  let commit = binding |> member "commit" |> to_string in
  let gate_cmd = binding |> member "gate_command" |> to_string in
  let roles = binding |> member "roles" |> to_list in
  let acceptance =
    match binding |> member "basis" |> member "acceptance" with
    | `List xs -> List.map to_string xs
    | _ -> [] in
  let head = run_git desk [ "rev-parse"; "HEAD" ] in
  let bp_line = first_line (read_file (Filename.concat desk "backpack.json")) in
  let launches =
    List.map (fun r ->
      let role = r |> member "role" |> to_string in
      let model = r |> member "model" |> to_string in
      let digest = r |> member "brief_digest" |> to_string in
      `Assoc [
        ("role", `String role);
        ("model", `String model);
        ("brief_digest", `String digest);
        ("child_id", `String ("fixture-" ^ role ^ "-" ^ digest));
      ]) roles in
  let dispatch_json =
    Yojson.Safe.to_string (`Assoc [ ("binding", `String binding_id); ("launches", `List launches) ]) ^ "\n" in
  write_file (Filename.concat dir "dispatch.json") dispatch_json;
  let corr_child =
    match List.find_opt (fun l -> (l |> member "role" |> to_string) = "correctness") launches with
    | Some l -> l |> member "child_id" |> to_string
    | None ->
        (match launches with l :: _ -> l |> member "child_id" |> to_string | [] -> "fixture-none") in
  let gate_rc = if verify_fail then 1 else 0 in
  let gate_checks = List.filter (fun c -> c = gate_cmd) acceptance in
  let extra_runs =
    List.filter_map (fun c ->
      if c = gate_cmd then None
      else
        Some (`Assoc [
          ("command", `String c);
          ("exit", `Int 0);
          ("output", `String "ok\n");
          ("checks", `List [ `String c ]);
          ("probe", `Bool false);
        ])) acceptance in
  let runs =
    (`Assoc [
      ("command", `String gate_cmd);
      ("exit", `Int gate_rc);
      ("output", `String (if verify_fail then "fail\n" else "ok\n"));
      ("checks", `List (List.map (fun s -> `String s) gate_checks));
      ("probe", `Bool false);
    ]) ::
    (`Assoc [
      ("command", `String "git rev-parse HEAD");
      ("exit", `Int 0);
      ("output", `String (head ^ "\n"));
      ("checks", `List []);
      ("probe", `Bool true);
    ]) :: extra_runs in
  let captures_json =
    Yojson.Safe.to_string (`Assoc [
      ("binding", `String binding_id);
      ("child_id", `String corr_child);
      ("head", `String head);
      ("receipt_override", `Null);
      ("runs", `List runs);
    ]) ^ "\n" in
  write_file (Filename.concat dir "captures.json") captures_json;
  let rule_list =
    let xs =
      String.split_on_char ',' rules
      |> List.map String.trim
      |> List.filter (fun s -> s <> "") in
    if verdict = "needs_fix" && xs = [] then [ "fixture.blocker" ] else xs in
  let role_files =
    List.map (fun r ->
      let role = r |> member "role" |> to_string in
      let my_rules = List.filter (fun ru -> owner_of_rule ru = role) rule_list in
      let findings =
        List.map (fun ru ->
          `Assoc [
            ("rule", `String ru);
            ("severity", `String (if verdict = "ship" then "minor" else "major"));
            ("mechanical", `Bool mechanical);
            ("owner_class", `Bool false);
            ("detail", `String "scratch review finding");
          ]) my_rules in
      let role_verdict = if findings = [] then "ship" else verdict in
      let body =
        Yojson.Safe.to_string (`Assoc [
          ("role", `String role);
          ("binding", `String desk);
          ("verdict", `String role_verdict);
          ("findings", `List findings);
          ("assumption", `String "the candidate declares its own gate");
          ("probe", `String "read the committed manifest");
          ("observation", `String bp_line);
          ("proof", `Assoc [
            ("kind", `String "source");
            ("path", `String "backpack.json");
            ("first", `Int 1);
            ("last", `Int 1);
            ("excerpt", `String bp_line);
          ]);
          ("uncertainty", `String "source alone cannot establish gate success");
        ]) ^ "\n" in
      let fname = role ^ ".json" in
      write_file (Filename.concat dir fname) body;
      (fname, body)) roles in
  let all_files = ("dispatch.json", dispatch_json) :: ("captures.json", captures_json) :: role_files in
  let hashes = List.map (fun (n, b) -> (n, `String (Blueprint.sha256 b))) all_files in
  let retained_json =
    Yojson.Safe.to_string (`Assoc [
      ("binding", `String binding_id);
      ("files", `Assoc hashes);
    ]) ^ "\n" in
  write_file (Filename.concat dir "retained.json") retained_json;
  let evidence_json =
    Yojson.Safe.to_string (`Assoc [
      ("version", `Int 1);
      ("binding", `String binding_id);
      ("commit", `String commit);
      ("results", `List (List.map (fun (n, _) -> `String n) role_files));
      ("captures", `String "captures.json");
    ]) ^ "\n" in
  let ev_path = Filename.concat dir "evidence.json" in
  write_file ev_path evidence_json;
  ev_path

let parse_grade_call args =
  match args with
  | "q" :: quest :: "n" :: node :: "e" :: "grade" :: rest -> Some (quest, node, rest)
  | "q" :: quest :: ("u" | "update") :: node :: "grade" :: rest -> Some (quest, node, rest)
  | _ -> None

let run_grade ~run args =
  match parse_grade_call args with
  | None -> run args
  | Some (quest, node, rest) ->
      let rec scan verdict vfail mech rules rel = function
        | [] -> (verdict, vfail, mech, rules, rel)
        | "--mechanical" :: tl -> scan verdict vfail true rules rel tl
        | "--verdict" :: v :: tl -> scan v vfail mech rules rel tl
        | "--verify-verdict" :: v :: tl -> scan verdict (v = "fail") mech rules rel tl
        | "--rule-ids" :: r :: tl -> scan verdict vfail mech r rel tl
        | "--release-desk" :: d :: tl -> scan verdict vfail mech rules (Some d) tl
        | _ :: _ :: tl -> scan verdict vfail mech rules rel tl
        | [ _ ] -> (verdict, vfail, mech, rules, rel) in
      let verdict, verify_fail, mechanical, rules, release_opt = scan "ship" false false "" None rest in
      let binding_opt, extra_args =
        match release_opt with
        | Some _ ->
            let r : Bp3_cli.cli_result = run [ "q"; quest; "n"; node; "r" ] in
            if r.exit_code <> 0 then (None, [])
            else
              (try
                 let b = Yojson.Safe.from_string r.stdout |> member "preparation" |> member "binding" in
                 if b = `Null then (None, []) else (Some b, [])
               with _ -> (None, []))
        | None ->
            let r_node : Bp3_cli.cli_result = run [ "q"; quest; "n"; node; "r" ] in
            if r_node.exit_code <> 0 then (None, [])
            else
              let st, next_att =
                try
                  let j = Yojson.Safe.from_string r_node.stdout in
                  let st = j |> member "state" |> to_string in
                  let na =
                    match j |> member "preparation" |> member "next_attempt" with
                    | `Int n when n > 0 -> n
                    | _ -> 1 in
                  (st, na)
                with _ -> ("", 1) in
              if st <> "handed_off" then (None, [])
              else
                let prep : Bp3_cli.cli_result = run [ "q"; quest; "n"; node; "prepare-grades"; "--attempt"; string_of_int next_att ] in
                if prep.exit_code <> 0 then (None, [])
                else
                  let b = Yojson.Safe.from_string prep.stdout |> member "grade_prep" |> member "binding" in
                  let run_id = b |> member "run_id" |> to_string in
                  (Some b, [ "--release-desk"; run_id ]) in
      match binding_opt with
      | None -> run args
      | Some binding ->
          let packet = build_packet ~binding ~verdict ~verify_fail ~mechanical ~rules in
          run (args @ extra_args @ [ "--evidence"; packet ])

let seed_grade ~db ~repo_root ~quest ~node ?(verdict = "ship") ?(mechanical = false)
    ?(rule_ids = []) ?(reason = "ok") ?(ts = "2026-12-18T10:00:20Z")
    ?(harness = "pi") ?(model = "test-model") ?(max_cycles = 10) () =
  Db.with_db ~path:db (fun conn ->
    let rid =
      match Repo_store.resolve_repo_id_for_read_in conn repo_root with
      | Some id -> id
      | None -> (Repo_store.upsert_in conn ~root_path:repo_root ~mode:"host" ~ts ()).repo_id in
    let nrow = Option.get (Store_db.get_node_in conn ~repo_id:rid ~quest ~node) in
    let next_state, next_cycle =
      if verdict = "ship" then ("landed", nrow.n_cycle)
      else if mechanical then ("todo", nrow.n_cycle + 1)
      else if nrow.n_cycle >= max_cycles then ("blocked", nrow.n_cycle)
      else ("todo", nrow.n_cycle + 1) in
    let extra =
      (if mechanical then [ ("fix_class", `String "mechanical") ] else []) @
      (if rule_ids <> [] then [ ("rule_ids", `List (List.map (fun s -> `String s) rule_ids)) ] else []) @
      (if next_state = "blocked" then [ ("block_kind", `String "cycle_cap") ] else []) in
    let ev : Store_db.new_event = {
      ne_ts = ts; ne_edge = "grade"; ne_from_st = nrow.n_state; ne_to_st = next_state;
      ne_cycle = next_cycle; ne_commit_sha = nrow.n_last_commit; ne_verdict = Some verdict;
      ne_reason = reason; ne_harness = harness; ne_model = model; ne_decider = "agent";
      ne_bp3_version = Gitx.bp3_version; ne_run_id = ""; ne_checkpoint = None; ne_extra = extra;
    } in
    match Store_db.append_node_event_in conn ~repo_id:rid ~quest ~node
            ~expect_seq:nrow.n_seq ~next_state ~next_cycle
            ?next_last_commit:nrow.n_last_commit ~event:ev () with
    | Ok _ -> ()
    | Error _ -> failwith ("seed_grade failed: " ^ quest ^ "/" ^ node))
