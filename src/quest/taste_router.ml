open Syntax.Result_syntax
open Gitx
open Taste_router_target

let help = {|bp3 taste - discover local judgments and route to one approved installation
  bp3 taste list [--format json|table|list]           list names without launching hosts
  bp3 taste status [repo] [--format json|table]      inspect counts; list format only without repo
  bp3 taste compare <repo>.<taste> [--format json|table]  compare aggregate outcomes
  bp3 taste review <repo>.<taste>                    confirm and use the host terminal
Examples: bp3 taste list; bp3 taste status cap; bp3 taste compare cap.topics; bp3 taste review cap.topics
|}

let print_json fields =
  print_endline (Yojson.Safe.to_string (`Assoc (("ok", `Bool true) :: fields)))

let list fmt providers =
  let names p = List.map (fun local -> p.repo.name ^ "." ^ local) p.offers in
  match fmt with
  | "list" -> print_string (Db.format_list (List.concat_map names providers))
  | "table" ->
      print_string (Db.format_table ["repo"; "taste"]
        (List.concat_map (fun p -> List.map (fun n -> [p.repo.name; n]) (names p)) providers))
  | _ ->
      let row p = `Assoc ["repo", json_str p.repo.name; "repo_id", `Int p.repo.repo_id;
                          "canonical_root", json_str p.repo.root_path;
                          "tastes", `List (List.map json_str (names p))] in
      print_json ["providers", `List (List.map row providers)]

let status_row (name, result) =
  let details = match result with
    | Ok data -> ["available", `Bool true; "data", data]
    | Error e -> ["available", `Bool false; "error", `Assoc ["code", json_str e.ce_code]] in
  `Assoc (("repo", json_str name) :: details)

let cell data key =
  match Json_decode.assoc_opt key data with
  | Some (`String s) -> s
  | Some (`Int n) -> string_of_int n
  | _ -> "-"

let show_status fmt rows =
  let keys = Taste_router_wire.status_keys @ ["authorization";"execution";"freshness"] in
  let table_row (name, result) =
    match result with
    | Error e -> name :: ("unavailable:" ^ e.ce_code) :: List.map (fun _ -> "-") keys
    | Ok data ->
        let counts = Option.value ~default:`Null (Json_decode.assoc_opt "counts" data) in
        name :: "items" :: List.map (fun k ->
          cell (if List.mem k Taste_router_wire.status_keys then counts else data) k) keys in
  match fmt with
  | "list" -> print_string (Db.format_list (List.map fst rows))
  | "table" -> print_string (Db.format_table ("repo" :: "unit" :: keys) (List.map table_row rows))
  | _ -> print_json ["providers", `List (List.map status_row rows)]

let show_compare fmt name data =
  match fmt, data with
  | "table", `Assoc fields ->
      let keys = List.map fst fields in
      print_string (Db.format_table ("repo" :: keys) [name :: List.map (cell data) keys])
  | _ -> print_json ["repo", json_str name; "data", data]

let aggregate ~canceled ~invoke fmt providers =
  let rec gather acc = function
    | _ when canceled () -> Taste_router_wire.failure Names.e_provider_failed
    | [] -> Ok (List.rev acc)
    | p :: rest ->
        let result = invoke ~canceled p Taste_router_wire.Counts in
        gather ((p.repo.name,result) :: acc) rest in
  let* rows = gather [] providers in
  if rows <> [] && List.for_all (fun (_,r) -> Result.is_error r) rows then
    cli_error Names.e_provider_failed (`Assoc ["providers", `List (List.map status_row rows)])
      "All Taste providers unavailable." 1
  else Ok (show_status fmt rows)

let route ~home repos fmt cmd =
  let verify p () = Taste_router_binding.verify ~home repos p in
  let invoke ~canceled p query =
    Taste_router_process.invoke ~canceled ~verify:(verify p) query in
  match cmd with
  | List ->
      let+ rows = providers repos in list fmt rows
  | All ->
      let* rows = providers repos in
      Taste_router_process.with_cancellation (fun canceled -> aggregate ~canceled ~invoke fmt rows)
  | Target (name, request) ->
      let* p = resolve repos name request in
      match request with
      | Status ->
          let+ data = Taste_router_process.with_cancellation (fun canceled ->
            invoke ~canceled p Taste_router_wire.Counts) in
          show_status fmt [name, Ok data]
      | Compare local ->
          let+ data = Taste_router_process.with_cancellation (fun canceled ->
            invoke ~canceled p (Taste_router_wire.Comparison local)) in
          show_compare fmt name data
      | Review _ ->
          let* _ = verify p () in
          Taste_router_wire.failure Names.e_provider_failed

let run args =
  if List.exists Cli.is_help args then (print_string help; 0)
  else unwrap_cli_result (
    let* cmd, fmt = parse ~stdout_is_tty:(Db.stdout_is_tty ()) args in
    let* repos = registered () in
    let+ () = route ~home:(Sys.getenv_opt "HOME") repos fmt cmd in 0)
