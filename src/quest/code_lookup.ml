(* Obligations are independent of the advisory catalog. *)
open Syntax.Result_syntax
open Gitx

type book = { spec : Quest_spec.t; binding : Blueprint.binding }
type host = {
  manifest : Backpack.t;
  context : Context_spec.t;
  commit : string;
  book : book option;
}

type component = { id : string option; facets : string list; nodes : string list }
type projection = { required : Yojson.Safe.t; components : component list }

let strings xs = `List (List.map json_str xs)

let invalid path errors =
  cli_error Names.e_invalid_spec
    (`Assoc ["path", json_str path; "errors", strings errors])
    "Repair the committed input and its references." 1

let resolve_book ~quest ~commit ~blob spec =
  let+ binding = Quest_spec.resolve_blueprint ~quest ~revision:commit ~blob spec
    |> function Ok b -> Ok b | Error es -> invalid (Store.quest_json_path quest) es in
  { spec; binding }

let gate = function None -> json_str "undeclared" | Some g -> json_str g

let governance (host : host) =
  let grading = host.context.grading in
  let ids rules = strings (List.map (fun r -> r.Context_spec.r_id) rules) in
  [ "execution.gate", gate host.manifest.execution_gate;
    "grading.gate", gate (Option.map (fun g -> g.Context_spec.gc_gate_command) grading);
    "context.json#chapters.rules", ids host.context.rules.rc_rules;
    "context.json#chapters.grading", ids (match grading with None -> [] | Some g -> g.gc_rules) ]

let prove_by_json (pb : Quest_spec.prove_by) =
  if pb.pb_legacy then strings pb.pb_cmds
  else `Assoc ["cmds", strings pb.pb_cmds; "checks", strings pb.pb_checks]

let acceptance (n : Quest_spec.node_spec) =
  let a = n.acceptance in
  `Assoc ["node", json_str n.id; "objective", json_str a.objective;
          "prove_by", prove_by_json a.prove_by; "done_when", json_str a.done_when;
          "trace", strings a.trace]

let obligation (v : Blueprint.Verified.t) (o : Blueprint.obligation) =
  let q, component, check = o.key in
  let contributor (quest, node) = `Assoc ["quest", json_str quest; "node", json_str node] in
  `Assoc ["quest", json_str q; "component", json_str component; "check", json_str check;
          "referrers", strings o.referrers;
          "contributors", `List (List.map contributor o.definition.contributors);
          "definition", `Assoc ["commit", json_str v.revision;
            "path", json_str (Layout.quest_dir q ^ "/" ^ v.pin.path);
            "sha256", json_str v.pin.sha256]]

let selected spec = function
  | None -> Ok (None, Quest_spec.nodes spec)
  | Some id ->
      match Quest_spec.find_node spec id with
      | None -> cli_not_found "node" (spec.quest ^ "/" ^ id)
      | Some n -> Ok (Some n.id, [n])

let components (r : Blueprint.resolved) nodes =
  let scopes = List.filter (fun s -> List.mem s.Blueprint.node_id nodes) r.scopes in
  let used_by f = List.filter_map (fun s ->
    if f s.Blueprint.components_used then Some s.node_id else None) scopes in
  let known = r.verified.snapshot.components |> List.filter_map (fun c ->
    let id = c.Blueprint.component_id in
    match used_by (List.mem id) with
    | [] -> None
    | refs -> Some { id = Some id; facets = List.sort String.compare c.facets; nodes = refs })
    |> List.sort (fun a b -> compare a.id b.id) in
  match used_by ((=) []) with
  | [] -> known
  | missing -> {id=None; facets=[]; nodes=missing} :: known

let project host scope =
  let outcome nodes checks components =
    let required = `Assoc (governance host @
      ["acceptance", `List (List.map acceptance nodes); "checks", `List checks]) in
    { required; components } in
  let scoped q node =
    match host.book with
    | None -> cli_not_found "quest" q
    | Some book when book.spec.quest <> q -> invalid (Store.quest_json_path q) ["wrong quest"]
    | Some book ->
        let* node, nodes = selected book.spec node in
        let ids = List.map (fun n -> n.Quest_spec.id) nodes |> List.sort String.compare in
        match book.binding with
        | Blueprint.Unpinned -> Ok (outcome nodes [] [{id=None; facets=[]; nodes=ids}])
        | Blueprint.Pinned r ->
            match Blueprint.obligations ?node r with
            | Error es -> invalid (Store.quest_json_path q) es
            | Ok checks -> Ok (outcome nodes (List.map (obligation r.verified) checks)
                (components r ids)) in
  match scope with
  | Cli.All -> Ok (outcome [] [] [])
  | Cli.Quest q -> scoped q None
  | Cli.Node (q, n) -> scoped q (Some n)

module Catalog = Engineering_catalog

let catalog_info catalog =
  let pack (id, version) = `Assoc ["id", json_str id; "version", `Int version] in
  `Assoc ["bp3_version", json_str bp3_version;
          "packs", `List (List.map pack (Catalog.inventory catalog))]

let scope_json = function
  | Cli.All -> json_str "unrestricted"
  | Cli.Quest q -> `Assoc ["quest", json_str q]
  | Cli.Node (q,n) -> `Assoc ["quest", json_str q; "node", json_str n]

let reason c facet =
  let opt = function None -> `Null | Some x -> json_str x in
  `Assoc ["component", opt c.id; "nodes", strings (List.sort String.compare c.nodes);
          "facet", opt facet]

let gaps components missing =
  components |> List.concat_map (fun c ->
    match c.facets with
    | [] -> [reason c None]
    | fs -> List.filter_map (fun f ->
        if List.mem f missing then Some (reason c (Some f)) else None) fs)

let summary scope components (row : Catalog.row) =
  let e = row.entry in
  let kind = List.find (fun (_,k) -> k = e.kind) Cli.code_kinds |> fst in
  let reasons = components |> List.filter_map (fun c ->
    if List.mem row.pack_id c.facets then Some (reason c (Some row.pack_id)) else None) in
  let relevance = if scope <> Cli.All && reasons = [] then json_str "outside_scope"
    else `List reasons in
  ["id", json_str e.id; "kind", json_str kind; "summary", json_str e.summary;
   "source", json_str row.pack_id; "version", `Int row.version; "relevance", relevance]

let host_tools (manifest : Backpack.t) =
  let declarations = match manifest.tool with
    | None -> []
    | Some t -> ["tool.bin", t.tm_bin; "tool.skill", t.tm_skill; "tool.skills_dir", t.tm_skills_dir]
        |> List.filter_map (fun (key,v) -> Option.map (fun s -> key, json_str s) v) in
  `Assoc (["source", json_str "backpack.json"; "uses_tools", strings manifest.uses_tools]
          @ declarations)

let answer ~catalog host (query : Cli.code_query) =
  let* {required; components} = project host query.scope in
  let scope = match query.scope with
    | Cli.All -> Catalog.All
    | _ -> Catalog.Facets (List.concat_map (fun c -> c.facets) components) in
  let kind = match query.action with Cli.List k -> k | Cli.Show _ -> None in
  let rows, missing = Catalog.select catalog ~scope ~kind in
  let fields = summary query.scope components in
  let+ payload = match query.action with
    | Cli.List _ -> Ok ("entries", `List (List.map (fun row -> `Assoc (fields row)) rows))
    | Cli.Show id ->
        match Catalog.find catalog id with
        | None -> cli_not_found "id" id
        | Some row ->
            let e = row.entry in
            Ok ("entry", `Assoc (fields row @
              ["example", json_str e.example; "counterexample", json_str e.counterexample;
               "rationale", json_str e.rationale; "reference", json_str e.reference;
               "probe", json_str e.probe; "host_tools", host_tools host.manifest])) in
  `Assoc ["ok", `Bool true; "repo", json_str host.manifest.repo; "commit", json_str host.commit;
          "catalog", catalog_info catalog; "scope", scope_json query.scope;
          "authority", json_str "advisory"; payload; "required", required;
          "gaps", `List (gaps components missing)]

let decode path = function Ok value -> Ok value | Error errors -> invalid path errors

let parse_host ~commit ~manifest ~context =
  let* manifest = Backpack.parse manifest |> Result.map_error (fun e -> [e])
    |> decode Layout.manifest_file in
  let+ context = Context_spec.parse_string ~expected_repo:manifest.repo context
    |> decode Layout.repo_context_file in
  {manifest; context; commit; book=None}

let parse_book host ~quest bytes =
  let* () = Store.check_slug_r quest in
  let path = Store.quest_json_path quest in
  let* spec = Quest_spec.parse_string bytes |> decode path in
  if spec.quest <> quest then invalid path ["unexpected quest: " ^ spec.quest]
  else if spec.home_repo <> "" && spec.home_repo <> host.manifest.repo then
    invalid path ["unexpected home_repo: " ^ spec.home_repo]
  else Ok spec

let attach host ~quest ~blob spec =
  let+ book = resolve_book ~quest ~commit:host.commit ~blob spec in
  {host with book=Some book}

(* The coordinator supplies trusted build evidence, never the host manifest. *)
type approval = {
  approved : host;
  artifact_sha256 : string;
  version : string;
  packs : (string * int) list;
}

let compare_field field expected observed =
  if expected = observed then Ok ()
  else cli_error Names.e_commit_mismatch
    (`Assoc ["field", json_str field; "expected", expected; "observed", observed])
    "Use the approved inputs or request a new review." 1

let policy host =
  let open Yojson.Safe.Util in
  let chapters = Context_spec.to_json host.context |> member "chapters" in
  let digest name = member name chapters |> Yojson.Safe.to_string |> Blueprint.sha256 |> json_str in
  let gate = function None -> `Null | Some command -> json_str command in
  `Assoc ["execution.gate", gate host.manifest.execution_gate;
          "grading.gate", gate (Option.map (fun g -> g.Context_spec.gc_gate_command) host.context.grading);
          "rules_sha256", digest "rules"; "grading_sha256", digest "grading"; "craft_sha256", digest "craft"]

let book_contract book =
  let rating = function
    | None -> `Null | Some Blueprint.Low -> json_str "low" | Some Medium -> json_str "medium"
    | Some High -> json_str "high" | Some Critical -> json_str "critical" in
  let scope (s : Blueprint.node_scope) =
    `Assoc ["node", json_str s.node_id; "components", strings s.components_used;
            "checks", `List (List.map (fun (c,k) -> strings [c;k]) s.checks_used);
            "correctness_radius", rating s.correctness_radius; "perf_radius", rating s.perf_radius] in
  match book with
  | None -> `Null
  | Some b ->
      let pin = match b.binding with
        | Blueprint.Unpinned -> `Null
        | Blueprint.Pinned r ->
            let p = r.verified.pin in
            `Assoc ["path", json_str p.path; "sha256", json_str p.sha256] in
      `Assoc ["quest", json_str b.spec.quest; "pin", pin;
              "acceptance", `List (List.map acceptance (Quest_spec.nodes b.spec));
              "scopes", `List (List.map scope (Quest_spec.blueprint_scopes b.spec))]

let verify ~expected ~catalog ~artifact_sha256 host =
  let prior = expected.approved in
  let* () = compare_field "repo" (json_str prior.manifest.repo) (json_str host.manifest.repo) in
  let* () = compare_field "commit" (json_str prior.commit) (json_str host.commit) in
  let* () = if Blueprint.valid_digest artifact_sha256 then Ok ()
    else invalid "artifact_sha256" ["expected a SHA-256 digest"] in
  let* () = compare_field "artifact_sha256" (json_str expected.artifact_sha256) (json_str artifact_sha256) in
  let* () = compare_field "bp3_version" (json_str expected.version) (json_str bp3_version) in
  let packs xs = `Assoc (List.map (fun (id,v) -> id, `Int v) xs) in
  let* () = compare_field "packs" (packs expected.packs) (packs (Catalog.inventory catalog)) in
  let* () = compare_field "policy" (policy prior) (policy host) in
  let binding = function None -> Blueprint.Unpinned | Some book -> book.binding in
  let review = Blueprint.compare_review ~approved:(binding prior.book) ~proposed:(binding host.book) in
  let* () = compare_field "book" (book_contract prior.book) (book_contract host.book) in
  match review with
  | Ok {review_required=false; _} -> Ok ()
  | _ -> compare_field "blueprint.review_required" (`Bool false) (`Bool true)

let bound_answer ~expected ~catalog ~artifact_sha256 host query =
  let* () = verify ~expected ~catalog ~artifact_sha256 host in
  answer ~catalog host query

let read_help =
  "bp3 code read Q N [--commit SHA]\n\
   Read a recorded handoff by full object ID (default: latest). Binary strings use tagged hex.\n\
   Example: bp3 code read parser node-parse-1-limit"

let parse_read args =
  let address quest node commit =
    let* () = Store.check_slug_r quest in
    let* () = Store.check_slug_r node in
    Ok (quest, Store.canon_node_id node, commit) in
  match args with
  | [quest; node] -> address quest node None
  | [quest; node; "--commit"; sha] ->
      address quest node (Some (String.lowercase_ascii sha))
  | _ -> cli_usage read_help
