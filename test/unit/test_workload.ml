open OUnit2
open Blueprint
open Workload

let ok = function Ok x -> x | Error es -> assert_failure (String.concat "; " es)
let reject label x = assert_bool label (Result.is_error x)
let revision = String.make 40 '1'
let fixture = String.make 64 'a'
let environment = String.make 64 'b'

let check ?(name="logical_scans") ?(comparison="absolute") ?(limit="100")
    ?(spread="20") ?(volume=100) ?(phase="mixed") ?(operation="read")
    ?(direction="at_most") ?(repeats=3) id =
  Printf.sprintf {|{"id":"%s","metric":{"name":"%s","comparison":"%s"},
    "direction":"%s","limit":%s,"repeats":%d,"max_spread":%s,
    "workload":{"operation":"%s","fixture":"%s","environment":"%s","phase":"%s",
      "load":{"volume":%d,"concurrency":2,"mix":[
        {"operation":"read","weight":80},{"operation":"write","weight":20}]}},
    "contributors":[{"quest":"product","node":"reader"}]}|}
    id name comparison direction limit repeats spread operation fixture environment phase volume

let verify quest checks =
  let component id = Printf.sprintf {|{"id":"%s","facets":[],"checks":[%s]}|}
      id (String.concat "," checks) in
  let bytes = Printf.sprintf {|{"version":1,"components":[%s,%s]}|}
      (component "db") (component "cache") in
  let pin = {path="blueprints/blueprint.v1.json"; sha256=sha256 bytes} in
  let repo_path = "docs/quests/" ^ quest ^ "/" ^ pin.path in
  Blueprint.verify ~quest ~revision ~pin ~blob:(Some {revision; repo_path; bytes; mode="100644"})

let scope node_id checks_used =
  {node_id; checks_used; components_used=["db"]; correctness_radius=Some Low; perf_radius=Some High}

let approved quest checks scopes =
  let verified = ok (verify quest checks) in
  quest, Pinned (ok (resolve verified scopes))

let select checks ids =
  required ~approved:[approved "product" checks
    [scope "reader" (List.map (fun id -> "db",id) ids)]] |> ok

let case_required _ =
  let scan = check ~volume:5 "scan" in
  let scopes = [scope "reader" ["db","scan"]; scope "writer" ["db","scan"; "cache","scan"]] in
  let a = approved "product" [scan] scopes and b = approved "other" [scan] scopes in
  let all = ok (required ~approved:[a;b;a]) in
  assert_equal all (ok (required ~approved:[b;a]));
  assert_equal ["other","cache","scan"; "other","db","scan";
                "product","cache","scan"; "product","db","scan"]
    (List.map (fun o -> o.key) all);
  assert_equal [] (select [scan] []);
  assert_equal (Ok []) (required ~approved:["product",Unpinned]);
  reject "no approval" (required ~approved:[]);
  reject "dropped pin" (required ~approved:[a; "product",Unpinned]);
  let changed = approved "product" [check ~volume:5 ~limit:"99" "scan"] scopes in
  reject "conflict" (required ~approved:[a;changed]);
  let digest x = (List.hd (ok (required ~approved:[x]))).definition_digest in
  assert_bool "repin" (digest a <> digest changed);
  assert_equal ~printer:Fun.id "333f8fa8368a6e4ef7a5a339e9f43e32a1e5c03e66869d3a4ddea9224133af54"
    (definition_digest ~sha256:fixture ("q","db","scan"));
  let verified = ok (verify "product" [scan]) in
  let broken scopes = required ~approved:["product",Pinned {verified;scopes}] in
  reject "lost scope" (broken []);
  reject "unresolved" (broken [scope "reader" ["db","absent"]]);
  reject "wrong owner" (required ~approved:["other",snd a]);
  let d = (List.hd all).definition in
  assert_bool "five realizable" (valid_policy d);
  let load = {d.workload.load with volume=3} in
  assert_bool "fractional offered work" (not (valid_policy
    {d with workload={d.workload with load}}));
  assert_bool "oversized budget" (not (valid_policy {d with limit=9007199254740992.}));
  List.iter (fun c -> reject c (verify "product" [c]))
    [check ~volume:3 "scan"; check ~limit:"9007199254740992" "scan";
     check ~spread:"1.5" "scan"]

let () = run_test_tt_main ("workload" >::: [
  "case_required" >:: case_required;
])
