(* Registration names a host; only its capabilities name local judgments. *)
open Syntax.Result_syntax
open Gitx

type request = Status | Compare of string | Review of string
type command = List | All | Target of string * request
type provider = { repo : Repo_store.repo; offers : string list }

let valid_repo s =
  String.split_on_char '.' s |> List.for_all Db.valid_slug

let valid_local s = Db.valid_slug s && s.[0] >= 'a' && s.[0] <= 'z'

let address s =
  let invalid () = cli_usage "expected <repo>.<taste>, e.g. cap.topics" in
  match String.rindex_opt s '.' with
  | None -> invalid ()
  | Some i ->
      let repo = String.sub s 0 i in
      let local = String.sub s (i+1) (String.length s-i-1) in
      if valid_repo repo && valid_local local then Ok (repo, local) else invalid ()

let command = function
  | ["list"] -> Ok List
  | ["status"] -> Ok All
  | ["status"; repo] when valid_repo repo -> Ok (Target (repo, Status))
  | [("review" | "compare") as verb; s] ->
      let+ repo, local = address s in
      Target (repo, if verb = "review" then Review local else Compare local)
  | _ -> cli_usage "see bp3 taste --help"

let parse ~stdout_is_tty args =
  let rec loop pos fmt args =
    match Db.split_opt_value "--format" args with
    | Some (Error msg) -> cli_usage msg
    | Some (Ok _) when fmt <> None -> cli_usage "duplicate --format"
    | Some (Ok (v, rest)) -> loop pos (Some v) rest
    | None ->
        match args with
        | x :: rest -> loop (x :: pos) fmt rest
        | [] ->
            let* cmd = command (List.rev pos) in
            let allowed = match cmd with
              | List | All -> ["json"; "table"; "list"]
              | Target (_, Review _) when fmt <> None -> []
              | Target _ -> ["json"; "table"] in
            match Db.resolve_format ~allowed ~stdout_is_tty fmt with
            | Ok fmt -> Ok (cmd, fmt)
            | Error msg -> cli_usage msg
  in loop [] None args

let registered () =
  try Ok (Option.value ~default:[] (Db.with_db_readonly Repo_store.list_in))
  with Db.Error _ ->
    cli_error Names.e_db_error (`Assoc []) "Cannot read registered providers." 1

let declarations (repo : Repo_store.repo) capabilities =
  let invalid () =
    cli_error Names.e_invalid_config (`Assoc []) "Check Taste capabilities in backpack.json." 2 in
  let rec collect base offers = function
    | [] ->
        (match base, offers with
         | false, [] -> Ok None
         | true, _ :: _ when valid_repo repo.name -> Ok (Some {repo; offers=List.rev offers})
         | _ -> invalid ())
    | "taste:provider" :: rest -> collect true offers rest
    | cap :: rest ->
        match String.split_on_char ':' cap with
        | ["taste"; "offers"; local] when valid_local local -> collect base (local :: offers) rest
        | "taste" :: ("provider" | "offers") :: _ -> invalid ()
        | _ -> collect base offers rest
  in collect false [] capabilities

let discover (repo : Repo_store.repo) =
  match Backpack.load_opt repo.root_path with
  | Error _ -> cli_error Names.e_invalid_config (`Assoc []) "Invalid backpack.json." 2
  | Ok None -> Ok None
  | Ok (Some book) -> declarations repo book.provides

let providers repos =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | repo :: rest ->
        let* row = discover repo in
        loop (match row with None -> acc | Some p -> p :: acc) rest
  in loop [] repos

let unbound () =
  cli_error Names.e_unbound_provider (`Assoc []) "Check the owner-approved Taste installation." 2

let resolve repos name request =
  match List.find_opt (fun (r : Repo_store.repo) -> r.name = name) repos with
  | None -> cli_not_found "repo" name
  | Some repo ->
      let* provider = discover repo in
      match provider, request with
      | None, _ -> unbound ()
      | Some p, (Compare local | Review local) when not (List.mem local p.offers) ->
          cli_error Names.e_unknown_taste (`Assoc []) "Use an exact name from bp3 taste list." 2
      | Some p, _ -> Ok p
