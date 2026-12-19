(* Only approved Blueprint references create workload obligations. *)
open Syntax.Result_syntax

type key = string * string * string
type obligation = { key : key; definition : Blueprint.check; definition_digest : string }

let definition_digest ~sha256 (quest,component,check) =
  Blueprint.sha256 (String.concat "\000" ["bp3-check-v1";sha256;quest;component;check])

let valid_policy (d : Blueprint.check) =
  let load = d.workload.load in
  let integral n = Float.is_integer n && n >= 0. && n <= 9007199254740991. in
  List.for_all (fun (_,weight) ->
    Int64.(rem (mul (of_int load.volume) (of_int weight)) 100L = 0L)) load.mix &&
  match Blueprint.compared_unit d.metric with
  | "bytes" | "count" -> integral d.limit && integral d.max_spread
  | _ -> true

let select owner = function
  | Blueprint.Unpinned -> Ok (None, [])
  | Pinned {verified; scopes} ->
      if verified.quest <> owner || scopes = [] then Error ["unresolved scope: " ^ owner]
      else
        (* Recheck the public scope record before projecting references: the
           projection alone would silently omit a dangling check. *)
        let* resolved = Blueprint.resolve verified scopes in
        let* checks = Blueprint.obligations resolved in
        let sha256 = verified.pin.sha256 in
        let+ obligations = List.fold_left (fun acc (o : Blueprint.obligation) ->
          let* acc = acc in
          if valid_policy o.definition then
            Ok ({key=o.key; definition=o.definition;
                 definition_digest=definition_digest ~sha256 o.key} :: acc)
          else Error ["invalid policy: " ^ o.definition.check_id]) (Ok []) checks in
        Some verified.pin, obligations

let required ~approved =
  let add acc (owner,binding) =
    let* pins, obligations = acc in
    let* pin, selected = select owner binding in
    match List.assoc_opt owner pins with
    | Some prior when prior <> pin -> Error ["conflicting pins: " ^ owner]
    | _ -> Ok ((owner,pin)::pins, selected @ obligations) in
  match approved with
  | [] -> Error ["missing approved scope"]
  | _ ->
      let+ _, obligations = List.fold_left add (Ok ([],[])) approved in
      List.sort_uniq (fun a b -> compare (a.key,a.definition_digest) (b.key,b.definition_digest))
        obligations
