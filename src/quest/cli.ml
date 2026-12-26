(* cli — argv helpers for the bp3 q door: flag parsing, verb
   spellings, dep lists. Pure but for typed usage refusals;
   moved out of main.ml (test-pyramid unit.4) so unit tests
   can link them. main.ml includes this module. *)
open Gitx

type flags = {
  evidence : string option; reason : string option; commit : string option; verdict : string option;
  target : string option; typ : string option; kind : string option;
  depends_on : string option; fmt : string option; verify_verdict : string option;
  mechanical : bool; allow_protected : bool;
  max_iterations : int option; outcome : string option; note : string option;
  file : string option; fast : bool;
  chapter : string option; rule_ids : string list;
  prepare_desk : bool; base : string option;
  prepare_grades : bool; attempt : int option; release_desk : string option;
  show : bool; expect_seq : int option;
  skip_verify : bool; skip_verify_map : string option; skip_verify_reason : string option;
}

let parse_flags args =
  let rec loop acc args =
    match Db.split_opt_value "--format" args with
    | Some (Error msg) -> usage msg
    | Some (Ok (v, rest)) -> add acc "format" v rest
    | None -> (
        match args with
        | [] -> acc
        | "--reason" :: v :: rest -> add acc "reason" v rest
        | "--commit" :: v :: rest -> add acc "commit" v rest
        | "--verdict" :: v :: rest -> add acc "verdict" v rest
        | "--target" :: v :: rest -> add acc "target" v rest
        | "--type" :: v :: rest -> add acc "type" v rest
        | "--kind" :: v :: rest -> add acc "kind" v rest
        | "--depends-on" :: v :: rest -> add acc "depends-on" v rest
        | "--verify-verdict" :: v :: rest -> add acc "verify-verdict" v rest
        | "--max-iterations" :: v :: rest -> add acc "max-iterations" v rest
        | "--outcome" :: v :: rest -> add acc "outcome" v rest
        | "--note" :: v :: rest -> add acc "note" v rest
        | "--file" :: v :: rest -> add acc "file" v rest
        | "--chapter" :: v :: rest -> add acc "chapter" v rest
        | "--rule-ids" :: v :: rest -> add acc "rule-ids" v rest
        | "--base" :: v :: rest -> add acc "base" v rest
        | "--attempt" :: v :: rest -> add acc "attempt" v rest
        | "--release-desk" :: v :: rest -> add acc "release-desk" v rest
        | "--expect-seq" :: v :: rest -> add acc "expect-seq" v rest
        | "--skip-verify-map" :: v :: rest -> add acc "skip-verify-map" v rest
        | "--skip-verify-reason" :: v :: rest -> add acc "skip-verify-reason" v rest
        | "--skip-verify" :: rest ->
            if acc.skip_verify then usage "duplicate flag --skip-verify"
            else loop { acc with skip_verify = true } rest
        | "--mechanical" :: rest ->
            if acc.mechanical then usage "duplicate flag --mechanical"
            else loop { acc with mechanical = true } rest
        | "--allow-protected" :: rest ->
            if acc.allow_protected then usage "duplicate flag --allow-protected"
            else loop { acc with allow_protected = true } rest
        | "--fast" :: rest ->
            if acc.fast then usage "duplicate flag --fast"
            else loop { acc with fast = true } rest
        | "--prepare-desk" :: rest ->
            if acc.prepare_desk then usage "duplicate flag --prepare-desk"
            else loop { acc with prepare_desk = true } rest
        | "--prepare-grades" :: rest ->
            if acc.prepare_grades then usage "duplicate flag --prepare-grades"
            else loop { acc with prepare_grades = true } rest
        | "--show" :: rest ->
            if acc.show then usage "duplicate flag --show"
            else loop { acc with show = true } rest
        | "--reason" :: [] | "--commit" :: [] | "--verdict" :: [] | "--target" :: []
        | "--type" :: [] | "--kind" :: [] | "--depends-on" :: []
        | "--verify-verdict" :: [] | "--max-iterations" :: [] | "--outcome" :: []
        | "--note" :: [] | "--file" :: [] | "--chapter" :: [] | "--rule-ids" :: []
        | "--base" :: [] | "--attempt" :: [] | "--release-desk" :: [] | "--expect-seq" :: []
        | "--skip-verify-map" :: [] | "--skip-verify-reason" :: [] ->
            usage "flag needs a value"
        | "--mode" :: _ -> usage mode_flag_usage
        | f :: _ when String.length f >= 7 && String.sub f 0 7 = "--mode=" ->
            usage mode_flag_usage
        | f :: _ when String.length f >= 2 && f.[0] = '-' && f.[1] = '-' ->
            (match String.index_opt f '=' with
             | Some _ -> usage ("unknown flag form: " ^ f)
             | None -> usage ("unknown flag: " ^ f))
        | stray :: _ -> usage ("stray positional: " ^ stray))
  and add acc name v rest =
    match name with
    | "reason" -> if acc.reason <> None then usage "duplicate flag --reason" else loop { acc with reason = Some v } rest
    | "commit" -> if acc.commit <> None then usage "duplicate flag --commit" else loop { acc with commit = Some v } rest
    | "verdict" -> if acc.verdict <> None then usage "duplicate flag --verdict" else loop { acc with verdict = Some v } rest
    | "target" -> if acc.target <> None then usage "duplicate flag --target" else loop { acc with target = Some v } rest
    | "type" -> if acc.typ <> None then usage "duplicate flag --type" else loop { acc with typ = Some v } rest
    | "kind" -> if acc.kind <> None then usage "duplicate flag --kind" else loop { acc with kind = Some v } rest
    | "depends-on" -> if acc.depends_on <> None then usage "duplicate flag --depends-on" else loop { acc with depends_on = Some v } rest
    | "verify-verdict" -> if acc.verify_verdict <> None then usage "duplicate flag --verify-verdict" else loop { acc with verify_verdict = Some v } rest
    | "note" -> if acc.note <> None then usage "duplicate flag --note" else loop { acc with note = Some v } rest
    | "file" -> if acc.file <> None then usage "duplicate flag --file" else loop { acc with file = Some v } rest
    | "chapter" -> if acc.chapter <> None then usage "duplicate flag --chapter" else loop { acc with chapter = Some v } rest
    | "rule-ids" ->
        if acc.rule_ids <> [] then usage "duplicate flag --rule-ids"
        else
          let ids =
            String.split_on_char ',' v
            |> List.map String.trim
            |> List.filter (fun s -> s <> "") in
          if ids = [] then usage "--rule-ids needs at least one non-empty rule id"
          else loop { acc with rule_ids = ids } rest
    | "max-iterations" ->
        if acc.max_iterations <> None then usage "duplicate flag --max-iterations"
        else
          (match int_of_string_opt v with
           | Some n when n >= 1 -> loop { acc with max_iterations = Some n } rest
           | _ -> usage "--max-iterations must be a positive integer")
    | "outcome" ->
        if acc.outcome <> None then usage "duplicate flag --outcome"
        else if v <> "hit" && v <> "missed" && v <> "inconclusive" then
          usage "--outcome must be hit, missed, or inconclusive"
        else loop { acc with outcome = Some v } rest
    | "base" ->
        if acc.base <> None then usage "duplicate flag --base"
        else if String.trim v = "" then usage "--base must be non-empty"
        else loop { acc with base = Some v } rest
    | "attempt" ->
        if acc.attempt <> None then usage "duplicate flag --attempt"
        else
          (match int_of_string_opt v with
           | Some n when n >= 1 -> loop { acc with attempt = Some n } rest
           | _ -> usage "--attempt must be a positive integer")
    | "release-desk" ->
        if acc.release_desk <> None then usage "duplicate flag --release-desk"
        else if String.trim v = "" then usage "--release-desk must be non-empty"
        else loop { acc with release_desk = Some v } rest
    | "expect-seq" ->
        if acc.expect_seq <> None then usage "duplicate flag --expect-seq"
        else
          (match int_of_string_opt v with
           | Some n when n >= 0 -> loop { acc with expect_seq = Some n } rest
           | _ -> usage "--expect-seq must be a non-negative integer")
    | "skip-verify-map" ->
        if acc.skip_verify_map <> None then usage "duplicate flag --skip-verify-map"
        else if String.trim v = "" then usage "--skip-verify-map must be non-empty"
        else loop { acc with skip_verify_map = Some (String.trim v) } rest
    | "skip-verify-reason" ->
        if acc.skip_verify_reason <> None then usage "duplicate flag --skip-verify-reason"
        else if String.trim v = "" then usage "--skip-verify-reason must be non-empty"
        else loop { acc with skip_verify_reason = Some (String.trim v) } rest
    | "format" ->
        if acc.fmt <> None then usage "duplicate flag --format"
        else
          (match
             Db.resolve_format ~allowed:[ "json"; "table"; "tree"; "list" ]
               ~stdout_is_tty:false (Some v)
           with
           | Ok resolved -> loop { acc with fmt = Some resolved } rest
           | Error msg -> usage msg)
    | _ -> usage ("unknown flag --" ^ name)
  in
  loop { evidence = None; reason = None; commit = None; verdict = None; target = None;
         typ = None; kind = None; depends_on = None; fmt = None;
         verify_verdict = None; mechanical = false; allow_protected = false;
         max_iterations = None; outcome = None; note = None;
         file = None; fast = false;
         chapter = None; rule_ids = [];
         prepare_desk = false; base = None;
         prepare_grades = false; attempt = None; release_desk = None;
         show = false; expect_seq = None;
         skip_verify = false; skip_verify_map = None; skip_verify_reason = None } args

let split_flags args =
  (* separate positionals (before first --flag) from flags; any positional
     after a flag value that is not consumed is stray -> caught in parse *)
  let rec go pos flags = function
    | [] -> (List.rev pos, flags)
    | a :: rest when String.length a >= 2 && a.[0] = '-' && a.[1] = '-' ->
        (List.rev pos, a :: rest @ flags)
    | a :: rest -> go (a :: pos) flags rest in
  let (pos, fl) = go [] [] args in
  (pos, parse_flags fl)

(* Evidence belongs to the grade edge, never to the generic quest flags.
   Validate the edge grammar before delegating shared value decoding. *)
let edge_flags edge args =
  if edge <> "grade" then split_flags args else
  let rec collect evidence rev = function
    | [] -> evidence,List.rev rev
    | "--mechanical"::tail -> collect evidence ("--mechanical"::rev) tail
    | (("--evidence"|"--verdict"|"--verify-verdict"|"--rule-ids"|"--release-desk"|
        "--reason"|"--commit"|"--format") as flag)::v::tail
        when String.trim v <> "" && not (String.starts_with ~prefix:"--" v) ->
        if flag <> "--evidence" then collect evidence (v::flag::rev) tail
        else if evidence <> None then usage "duplicate flag --evidence"
        else collect (Some v) rev tail
    | f::tail when String.starts_with ~prefix:"--format=" f -> collect evidence (f::rev) tail
    | flag::_ -> usage ("misplaced grade flag or missing value: " ^ flag) in
  let evidence,shared = collect None [] args in
  let parsed = parse_flags shared in
  (match parsed.verdict with None | Some ("ship"|"needs_fix") -> () | _ -> usage "invalid verdict");
  (match parsed.verify_verdict with None | Some ("pass"|"fail") -> () | _ -> usage "invalid verification");
  [],{parsed with evidence}

let parse_dep_list = function
  | Some s when s <> "" ->
      List.fold_right (fun d acc ->
        let d = String.trim d in if d = "" || List.mem d acc then acc else d :: acc)
        (String.split_on_char ',' s) []
  | _ -> []


let normalize_verb = function
  | "c" | "create" -> "c" | "r" | "read" -> "r"
  | "u" | "update" -> "u" | "d" | "delete" -> "d"
  | other -> other

let is_verb = function "c" | "create" | "r" | "read" | "u" | "update" | "d" | "delete" -> true | _ -> false


let is_help = function "-h" | "--help" -> true | _ -> false

let reject_approve_flags fl =
  if fl.show then usage "--show is only valid on bp3 q approve";
  if fl.expect_seq <> None then usage "--expect-seq is only valid on approve"

let reject_skip_verify_flags fl =
  if fl.skip_verify || fl.skip_verify_map <> None || fl.skip_verify_reason <> None then
    usage "--skip-verify, --skip-verify-map, and --skip-verify-reason are only valid on handoff"

type pending_approval = {
  pa_quest : string;
  pa_node : string;
  pa_kind : string;
  pa_seq : int;
}

let select_pending_approval ?quest candidates =
  match candidates with
  | [ c ] -> Ok c
  | [] ->
      let facts, msg =
        match quest with
        | Some q ->
            (`Assoc [ ("quest", json_str q) ],
             "No pending ready human-actor or human-gate node in quest: " ^ q)
        | None ->
            (`Assoc [], "No pending ready human-actor or human-gate node found.") in
      cli_error Names.e_not_found facts msg 2
  | many ->
      let cands_json =
        `List (List.map (fun c ->
          `Assoc [
            ("quest", json_str c.pa_quest);
            ("node", json_str c.pa_node);
            ("kind", json_str c.pa_kind);
            ("seq", `Int c.pa_seq);
          ]) many) in
      let facts =
        match quest with
        | Some q -> `Assoc [ ("quest", json_str q); ("candidates", cands_json) ]
        | None -> `Assoc [ ("candidates", cands_json) ] in
      cli_error Names.e_conflict facts
        "Multiple pending human approval nodes; pass <quest> <node> explicitly." 1

type code_scope = All | Quest of string | Node of string * string
type code_action = List of Engineering_catalog.kind option | Show of string
type code_query = { scope : code_scope; action : code_action }

let code_kinds =
  let open Engineering_catalog in
  [ "coding", Coding; "testing", Testing; "profiling", Profiling; "reference", Reference ]

let parse_code argv =
  let open Syntax.Result_syntax in
  let rec flags action quest node = function
    | [] ->
        let+ scope = match quest, node with
          | None, None -> Ok All
          | Some q, None -> Ok (Quest q)
          | Some q, Some n -> Ok (Node (q, n))
          | None, Some _ -> cli_usage "--node requires --quest" in
        { scope; action }
    | "--quest" :: q :: rest when quest = None ->
        let* () = Store.check_slug_r q in
        flags action (Some q) node rest
    | "--node" :: n :: rest when node = None ->
        let* () = Store.check_slug_r n in
        flags action quest (Some n) rest
    | "--kind" :: k :: rest when action = List None ->
        (match List.assoc_opt k code_kinds with
         | Some kind -> flags (List (Some kind)) quest node rest
         | None -> cli_usage ("unknown --kind: " ^ k))
    | arg :: _ -> cli_usage ("unexpected, incomplete or duplicate argument: " ^ arg) in
  match argv with
  | verb :: rest when verb = Names.verb_list -> flags (List None) None None rest
  | "show" :: id :: rest when Engineering_catalog.valid_id id -> flags (Show id) None None rest
  | "show" :: id :: _ -> cli_usage ("invalid practice id: " ^ id)
  | [ "show" ] -> cli_usage "show requires a practice id"
  | arg :: _ -> cli_usage ("unknown code verb: " ^ arg)
  | [] -> cli_usage "expected code list or show"

