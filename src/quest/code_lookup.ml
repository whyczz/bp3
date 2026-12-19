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

let acceptance (n : Quest_spec.node_spec) =
  let a = n.acceptance in
  `Assoc ["node", json_str n.id; "objective", json_str a.objective;
          "prove_by", strings a.prove_by; "done_when", json_str a.done_when;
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
