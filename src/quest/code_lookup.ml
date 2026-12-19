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
