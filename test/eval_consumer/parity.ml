(* Compare valid synthetic labels; only the pinned reference speaks JSON. *)
module Routing = struct
  type routes = (string * string list) list
  type prediction = { routes : routes; unmatched : string list; tags : string list }
  type answer = { routes : routes; unmatched : string list; tags : string list option }
  type difference = Routes | Unmatched | Tags

  let pairs routes =
    routes
    |> List.concat_map (fun (address, topics) ->
         List.map (fun topic -> address, topic) topics)
    |> List.sort compare

  let sorted = List.sort String.compare

  let differences (got : prediction) (want : answer) =
    [ Routes, pairs got.routes <> pairs want.routes;
      Unmatched, sorted got.unmatched <> sorted want.unmatched;
      Tags, Option.fold ~none:false ~some:(fun ts -> sorted got.tags <> sorted ts) want.tags ]
    |> List.filter_map (fun (reason, differs) -> if differs then Some reason else None)
end

open Routing
module Grade = Bp3.Taste.Evals.Make (Routing)

let reference (got : prediction) (want : answer option) =
  let strings xs = `List (List.map (fun s -> `String s) xs) in
  let route (address, topics) =
    `Assoc ["address", `String address; "topics", strings topics]
  in
  let actual = `Assoc [
    "routes", `List (List.map route got.routes);
    "unmatched", strings got.unmatched;
    "tags", strings got.tags
  ] in
  let expected = match want with
    | None -> `Null
    | Some answer ->
        let routes = List.map (fun (k, ts) -> k, strings ts) answer.routes in
        let tags = match answer.tags with None -> [] | Some ts -> ["tags", strings ts] in
        let fields = ["routes", `Assoc routes; "unmatched", strings answer.unmatched] in
        fst (Eval.expected (Yojson.Basic.to_string (`Assoc (fields @ tags))))
  in
  Eval.score actual expected

let reason = function Routes -> "routes" | Unmatched -> "unmatched" | Tags -> "tags"

let result = function
  | Bp3.Taste.Evals.Pending -> "pending", []
  | Pass -> "pass", []
  | Fail (first, rest) -> "fail", List.map reason (first :: rest)

let describe (verdict, reasons) = String.concat " " (verdict :: reasons)

let prediction : prediction = {
  routes = ["alpha", ["work.plan"; "work.done"]; "beta", ["sport.run"]];
  unmatched = ["art.draw"; "art.paint"];
  tags = ["today"; "later"];
}

let correct = {
  routes = prediction.routes; unmatched = prediction.unmatched; tags = Some prediction.tags;
}

let permuted = {
  routes = ["beta", ["sport.run"]; "alpha", ["work.done"; "work.plan"]];
  unmatched = List.rev prediction.unmatched; tags = Some (List.rev prediction.tags);
}

let swapped = {
  correct with routes = ["alpha", ["work.plan"; "sport.run"]; "beta", ["work.done"]];
}

let fixtures = [
  "pending", None, ("pending", []);
  "correct", Some correct, ("pass", []);
  "ignored-tags", Some { correct with tags = None }, ("pass", []);
  "empty-tags", Some { correct with tags = Some [] }, ("fail", ["tags"]);
  "swapped-routes", Some swapped, ("fail", ["routes"]);
  "unmatched", Some { correct with unmatched = [] }, ("fail", ["unmatched"]);
  "permuted", Some permuted, ("pass", []);
  "combined", Some { swapped with unmatched = []; tags = Some ["later"] },
    ("fail", ["routes"; "unmatched"; "tags"]);
]

let check (name, answer, expected) =
  let cap = reference prediction answer in
  let grade = result (Grade.score prediction answer) in
  if grade <> cap || cap <> expected then (
    Printf.eprintf "%s mismatch: bp3=%s cap=%s expected=%s\n"
      name (describe grade) (describe cap) (describe expected);
    exit 1);
  Printf.printf "%s: %s\n" name (describe grade)

let () = List.iter check fixtures
