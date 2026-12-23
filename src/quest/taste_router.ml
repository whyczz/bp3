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

let route ~home repos fmt = function
  | List ->
      let+ rows = providers repos in list fmt rows
  | All ->
      let* rows = providers repos in
      if rows = [] then Ok (list fmt []) else
      cli_error Names.e_provider_failed (`Assoc []) "No status available." 1
  | Target (name, request) ->
      let* provider = resolve repos name request in
      let* _ = Taste_router_binding.verify ~home repos provider in
      cli_error Names.e_provider_failed (`Assoc []) "Provider execution unavailable." 1

let run args =
  if List.exists Cli.is_help args then (print_string help; 0)
  else unwrap_cli_result (
    let* cmd, fmt = parse ~stdout_is_tty:(Db.stdout_is_tty ()) args in
    let* repos = registered () in
    let+ () = route ~home:(Sys.getenv_opt "HOME") repos fmt cmd in 0)
