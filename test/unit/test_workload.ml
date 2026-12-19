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

module E = Workload_evidence

let baseline = String.make 40 '2'
let binding = "repo/product/reader/1/1/run/contract/policy/brief"
let envelope ?(token=binding) ?(rev=revision) ?(base=baseline) series =
  Printf.sprintf {|{"binding":"%s","revision":"%s","baseline":"%s","series":[%s]}|}
    token rev base (String.concat "," series)

let series ?(unit="count") ?digest o pairs =
  let quest,component,id = o.key in
  Printf.sprintf {|{"quest":"%s","component":"%s","check":"%s",
      "definition_digest":"%s","unit":"%s","pairs":[%s]}|}
    quest component id (Option.value ~default:o.definition_digest digest)
    unit (String.concat "," pairs)

let offered reads writes =
  Printf.sprintf {|{"operation":"read","count":%s},{"operation":"write","count":%s}|}
    reads writes

let side ?(data=fixture) ?(env=environment) ?(phase="mixed") ?(op="read")
    ?(workers=2) ?(mix=offered "80" "20") value =
  Printf.sprintf {|{"fixture":"%s","environment":"%s","phase":"%s","operation":"%s",
    "concurrency":%d,"offered":[%s],"value":%s}|} data env phase op workers mix value

let pair i a b =
  Printf.sprintf {|{"index":%d,"baseline":%s,"candidate":%s}|} i a b

let sample i n = pair i (side "10") (side n)
let scan = List.hd (select [check "scan"] ["scan"])

let errors = function Error es -> es | Ok _ -> assert_failure "unexpected success"
let contains es fragment =
  let msg = String.concat "; " es in
  assert_bool (fragment ^ " missing from " ^ msg)
    (try ignore (Str.search_forward (Str.regexp_string fragment) msg 0); true
     with Not_found -> false)

let case_decode _ =
  let raw pairs =
    let env = ok (E.decode (envelope [series scan pairs])) in
    (ok (E.decode_series (List.hd env.series))).pairs in
  assert_equal [] (raw []);
  reject "invalid JSON" (E.decode "{");
  let decode s = E.decode_pair scan.definition.metric (Yojson.Safe.from_string s) in
  let big = ok (decode (sample 1 "9007199254740991")) in
  assert_equal (E.Count 9007199254740991) big.candidate.value;
  List.iter (fun n -> reject n (decode (sample 1 n)))
    ["9007199254740992";"9007199254740993";"1.0";"-1";"1e400";"null"];
  reject "incomplete" (decode {|{"index":1}|});
  let bad = pair 1 (side ~mix:(offered "1.5" "20") "-1") (side "1e400") in
  let bad = {|{"limit":1,"variance":0,"index":2,|} ^
    String.sub bad 1 (String.length bad - 1) in
  let es = errors (decode bad) in
  List.iter (contains es) ["unknown key pair.limit";"unknown key pair.variance";
    "duplicate key pair.index";"count";"baseline";"candidate"];
  let siblings = raw [bad;sample 2 "5"] |> List.map (E.decode_pair scan.definition.metric) in
  match siblings with
  | [Error _; Ok p] -> assert_equal 2 p.index
  | _ -> assert_failure "lost raw sibling"

let () = run_test_tt_main ("workload" >::: [
  "case_decode" >:: case_decode;
  "case_required" >:: case_required;
])
