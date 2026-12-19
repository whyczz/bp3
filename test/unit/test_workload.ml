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
    "duplicate key pair.index";"baseline: offered[0]: count must be an integer";
    "baseline: value outside";"candidate: value must be an integer"];
  let siblings = raw [bad;sample 2 "5"] |> List.map (E.decode_pair scan.definition.metric) in
  match siblings with
  | [Error _; Ok p] -> assert_equal 2 p.index
  | _ -> assert_failure "lost raw sibling"

let expected : E.expected = {binding; revision; baseline=Some baseline}
let matched ?(attempt=expected) required raw =
  E.match_attempt ~expected:attempt ~required raw
let indices (m : E.matched) =
  List.map (fun (_,p) -> p.E.index) m.observations
let paths (m : E.submission) = List.map (fun e -> e.E.path) m.invalid_proof

let case_attempt _ =
  let none = matched ~attempt:{expected with baseline=None} [] None in
  assert_bool "approved absence" (E.not_applicable none);
  let missing = matched [scan] None in
  assert_bool "required" (not (E.not_applicable missing));
  assert_bool "missing" (E.missing (List.hd missing.checks));
  let samples = [sample 1 "1"; sample 2 "2"; sample 3 "3"] in
  let observations = [series scan samples] in
  let raw = Some (envelope observations) in
  let full = matched [scan] raw in
  assert_equal [] full.invalid_proof;
  assert_bool "complete" (not (E.missing (List.hd full.checks)));
  assert_equal [1;2;3] (indices (List.hd full.checks));
  let refuse m =
    assert_bool "invalid" (paths m <> []);
    List.iter (fun c -> assert_equal [] (indices c)) m.checks in
  List.iter (fun binding -> refuse (matched ~attempt:{expected with binding} [scan] raw))
    [binding ^ "/retry";binding ^ "/contract2";"map/combined";" " ^ binding];
  refuse (matched ~attempt:{expected with baseline=None} [scan] raw);
  refuse (matched [scan] (Some (envelope ~base:(String.make 40 '3') observations)));
  refuse (matched [scan] (Some (envelope ~token:" " observations)));
  refuse (matched [scan] (Some "{"));
  let wrong = matched [scan] (Some (envelope ~rev:baseline observations)) in
  refuse wrong;
  assert_equal [E.Commit_mismatch] (List.map (fun e -> e.E.reason) wrong.invalid_proof);
  let unexpected = matched [] raw in
  refuse unexpected;
  assert_bool "not empty proof" (not (E.not_applicable unexpected));
  let cache = {scan with key=("product","cache","scan")} in
  let digest = definition_digest ~sha256:fixture cache.key in
  refuse (matched [scan] (Some (envelope [series ~digest scan samples])))

let case_partition _ =
  let other = List.hd (select [check "other"] ["other"]) in
  let run xs = matched [other;scan] (Some (envelope xs)) in
  let good = series other [sample 1 "5"] in
  let s = series scan [sample 2 "7";sample 1 "6"] in
  let short = run [s;good] in
  assert_equal [] (paths short);
  assert_bool "short" (List.for_all E.missing short.checks);
  let keys m = List.map (fun (c : E.matched) ->
    c.obligation.key,indices c) m.E.checks in
  assert_equal [other.key,[1];scan.key,[1;2]] (keys short);
  assert_equal (keys short) (keys (run [good;series scan [sample 1 "6";sample 2 "7"]]));
  let dup = run [s;good;series ~digest:"stale" scan []] in
  assert_equal [other.key,[1];scan.key,[]] (keys dup);
  assert_equal ["series[0]";"series[2]"] (List.sort compare (paths dup));
  let dup = run [good;series scan [sample 2 "7";sample 1 "6";{|{"index":2}|};
                                   sample 0 "3";sample 4 "3"]] in
  assert_equal [other.key,[1];scan.key,[1]] (keys dup);
  assert_equal ["series[1].pairs[0]";"series[1].pairs[2]";"series[1].pairs[3]";
                "series[1].pairs[4]"] (List.sort compare (paths dup));
  let bad = run ["null";s] in
  assert_equal [other.key,[];scan.key,[1;2]] (keys bad);
  assert_bool "position" (List.for_all ((=) "series[0]") (paths bad) && paths bad <> [])

let case_ambiguous_identity _ =
  let other = List.hd (select [check "other"] ["other"]) in
  let run xs = matched [other;scan] (Some (envelope xs)) in
  let valid = [sample 1 "10";sample 2 "101";sample 3 "20"] in
  let good = series other [sample 1 "5"] in
  let expect path m =
    assert_equal [path] (paths m);
    assert_equal [[1];[1;2;3]] (List.map indices m.checks);
    let _,p = List.nth (List.nth m.checks 1).observations 1 in
    assert_equal (E.Count 101) p.candidate.value in
  List.iter (fun bad ->
    expect "series[1].pairs[3]" (run [good;series scan (valid @ [bad])]))
    [{|{"index":1,"index":2}|};{|{"index":2,"index":1}|}];
  List.iter (fun bad ->
    expect "series[0]" (run [bad;good;series scan valid]))
    [{|{"quest":"product","component":"db","check":"scan","check":"other"}|};
     {|{"quest":"product","component":"db","check":"other","check":"scan"}|}]

let one spec = List.hd (select [spec] ["metric"])
let compare_sample o a b =
  let raw = Yojson.Safe.from_string (pair 1 (side a) (side b)) in
  Result.bind (E.decode_pair o.definition.metric raw) (E.compare_pair o.definition)

let case_compare _ =
  let absolute = one (check ~name:"cpu" ~limit:"3" "metric") in
  let amplification = one (check ~name:"latency" ~comparison:"amplification"
    ~limit:"1.5" "metric") in
  let test o a b value breached =
    let result = ok (compare_sample o a b) in
    assert_equal value result.compared;
    assert_equal ~printer:string_of_bool breached result.breached in
  test absolute "0" "3" (E.Measure 3.) false;
  test absolute "0" "4" (E.Measure 4.) true;
  test amplification "2" "3" (E.Measure 1.5) false;
  test amplification "2" "4" (E.Measure 2.) true;
  let floor = one (check ~direction:"at_least" "metric") in
  test floor "1" "100" (E.Count 100) false;
  test floor "1" "99" (E.Count 99) true;
  List.iter (fun (a,b) -> reject "invalid ratio" (compare_sample amplification a b))
    ["0","1";"1e-300","1e300";"1e300","1e-300";"1","1e400"];
  let cap = one (check ~limit:"9007199254740990" "metric") in
  test cap "0" "9007199254740991" (E.Count 9007199254740991) true;
  List.iter (fun n -> reject n (compare_sample cap "0" n))
    ["9007199254740992";"9007199254740993"];
  let reads = one (check ~name:"physical_reads" ~comparison:"amplification"
    ~limit:"1.4" "metric") in
  test reads "10" "15" (E.Measure 1.5) true;
  reject "fractional raw count" (compare_sample reads "1" "1.5");
  test scan "1" "101" (E.Count 101) true

let case_distinct_metrics _ =
  let names = ["buffers";"logical_scans";"peak_rss";"physical_reads"] in
  let ids = ["buffers";"scans";"rss";"reads"] in
  let required = select (List.map2 (fun name id -> check ~name id) names ids) ids in
  List.iter (fun o ->
    let unit = raw_unit o.definition.metric.name in
    let m = matched required (Some (envelope [series ~unit o [sample 1 "101"]])) in
    assert_equal [] (paths m);
    List.iter (fun (c : E.matched) ->
      if c.obligation.key = o.key then (
        let _,p = List.hd c.observations in
        assert_bool "breach" (ok (E.compare_pair c.obligation.definition p)).breached)
      else assert_equal [] c.observations) m.checks) required

let case_offered _ =
  let run ?(unit="count") o a b =
    matched [o] (Some (envelope [series ~unit o [pair 1 a b]])) in
  let refused m =
    assert_bool "invalid" (paths m <> []);
    assert_equal [] (indices (List.hd m.checks)) in
  let good = side "1" in
  let reverse = side ~mix:{|{"operation":"write","count":20},{"operation":"read","count":80}|} "1" in
  List.iter (fun (a,b) ->
    let m = run scan a b in
    assert_equal [] (paths m);
    assert_equal [1] (indices (List.hd m.checks))) [good,reverse;reverse,good];
  refused (run ~unit:"bytes" scan good good);
  let load mix = side ~mix "1" in
  List.iter (fun bad ->
    refused (run scan good bad);
    refused (run scan bad good))
    [side ~phase:"cold" "1"; side ~data:environment "1"; side ~env:fixture "1";
     side ~workers:1 "1"; side ~op:"write" "1";
     load {|{"operation":"read","count":100}|};
     load (offered "100" "0");load (offered "40" "10");
     load (offered "2147483647" "1");load (offered "2147483648" "20");
     load (offered "80" "20" ^ {|,{"operation":"write","count":0}|});
     load (offered "80" "20" ^ {|,{"operation":"other","count":0}|})];
  let recovery = one (check ~phase:"recovery" ~name:"recovery_time" "metric") in
  let returning = side ~phase:"recovery" "1" in
  refused (run ~unit:"ms" recovery returning (side ~phase:"saturation" "1"));
  let ratio = one (check ~comparison:"amplification" "metric") in
  refused (run ~unit:"x" ratio good good);
  let small = one (check ~volume:5 "metric") in
  let exact = load (offered "4" "1") in
  assert_equal [] (paths (run small exact exact))

let plan specs ids =
  [approved "product" specs [scope "reader" (List.map (fun id -> "db",id) ids)]]

let evaluate approved rows =
  ok (E.evaluate ~approved ~expected (Some (envelope rows)))

let measured approved id values =
  let o = List.find (fun o -> o.key = ("product","db",id)) (ok (required ~approved)) in
  let w = o.definition.workload in
  let phase = match w.phase with
    | Warm -> "warm" | Cold -> "cold" | Saturation -> "saturation"
    | Mixed -> "mixed" | Recovery -> "recovery" in
  let obs = side ~phase ~op:w.operation in
  let pairs = List.mapi (fun i n -> pair (i+1) (obs "10") (obs n)) values in
  series ~unit:(raw_unit o.definition.metric.name) o (List.rev pairs)

let result (report : E.report) id =
  List.find (fun (r : E.check_result) -> r.key = ("product","db",id)) report.results

let case_dispersion _ =
  let run spread repeats values =
    let a = plan [check ~limit:"3" ~spread ~repeats "scan"] ["scan"] in
    result (evaluate a [measured a "scan" values]) "scan" in
  let equal = run "2" 2 ["2";"4"] in
  assert_equal (Some 2.) equal.spread;
  assert_equal (Some 1.) equal.variance;
  assert_equal [E.Failing] equal.reasons;
  assert_equal [2] equal.breaches;
  assert_equal [1,E.Count 2;2,E.Count 4]
    (List.map (fun (s : E.sample) -> s.repeat,s.compared) equal.samples);
  assert_equal [E.Noisy;E.Failing] (run "1" 2 ["2";"4"]).reasons;
  assert_equal [E.Missing;E.Noisy;E.Failing] (run "1" 3 ["2";"4"]).reasons;
  assert_equal [1;3] (run "1" 3 ["4";"2";"5"]).breaches;
  let empty = run "1" 2 [] in
  assert_equal (None,None,[E.Missing]) (empty.spread,empty.variance,empty.reasons);
  let adjacent = run "1" 2 ["9007199254740990";"9007199254740991"] in
  assert_equal (Some 0.25) adjacent.variance;
  let a = plan [check ~name:"cpu" "cpu"] ["cpu"] in
  let overflow = evaluate a [measured a "cpu" ["0";"1e300";"0"]] in
  assert_bool "nonfinite variance" (overflow.invalid_proof <> []);
  let cpu = result overflow "cpu" in
  assert_equal [2] cpu.breaches;
  assert_equal [E.Noisy;E.Failing] cpu.reasons;
  assert_equal None cpu.variance;
  assert_bool "overflow blocks" (not (E.satisfied overflow));
  let wide = plan [check ~name:"cpu" ~limit:"1e301" ~spread:"1e301" "cpu"] ["cpu"] in
  let invalid = evaluate wide [measured wide "cpu" ["0";"1e300";"0"]] in
  assert_bool "no false pass" (invalid.invalid_proof <> [] && not (E.satisfied invalid));
  assert_equal [] (result invalid "cpu").reasons

let case_partial_report _ =
  let a = plan [check "scan"] ["scan"] in
  let rows = [sample 1 "101";sample 2 "90";sample 3 "90"] in
  let bad entries =
    let r = evaluate a entries in
    assert_bool "invalid proof" (r.invalid_proof <> [] && not (E.satisfied r));
    let scan = result r "scan" in
    assert_equal [1] scan.breaches;
    assert_bool "breach retained" (List.mem E.Failing scan.reasons);
    scan.reasons in
  assert_equal (evaluate a [series scan rows]) (evaluate a [series scan (List.rev rows)]);
  assert_equal [E.Failing] (bad ["null";series scan rows]);
  assert_equal [E.Missing;E.Failing]
    (bad [series scan [sample 1 "101";sample 2 "-1";sample 3 "90"]]);
  let ratio = plan [check ~comparison:"amplification" ~limit:"1" "ratio"] ["ratio"] in
  let o = List.hd (ok (required ~approved:ratio)) in
  let r = evaluate ratio [series o [pair 1 (side "0") (side "1");sample 2 "11";sample 3 "9"]] in
  assert_equal [E.Missing;E.Failing] (result r "ratio").reasons;
  assert_equal ["series[0].pairs[0]"] (List.map (fun e -> e.E.path) r.invalid_proof);
  let absent = ok (E.evaluate ~approved:["product",Unpinned]
    ~expected:{expected with baseline=None} None) in
  assert_equal [] absent.results;
  assert_bool "not applicable" (E.satisfied absent);
  reject "never infer approval" (E.evaluate ~approved:[] ~expected None)

let case_demo _ =
  let specs = [
    check ~name:"latency" ~phase:"warm" ~limit:"5" "warm";
    check ~name:"latency" ~phase:"cold" "cold";
    check ~name:"logical_scans" "scan";
    check ~name:"physical_reads" ~comparison:"amplification" ~limit:"1.4" "reads";
    check ~name:"latency" ~operation:"write" "writes";
    check ~name:"throughput" ~phase:"saturation" ~direction:"at_least" "rate";
    check ~name:"recovery_time" ~phase:"recovery" ~spread:"10" "recovery"] in
  let ids = ["warm";"cold";"scan";"reads";"writes";"rate";"recovery"] in
  let a = plan specs ids in
  let row = measured a in
  let warm = row "warm" ["3";"3";"4"] in
  let failing = [warm;row "scan" ["90";"101";"90"];row "reads" ["12";"15";"12"];
    row "writes" ["95";"105";"95"];row "rate" ["100";"99";"101"]] in
  let r = evaluate a failing in
  assert_equal [] r.invalid_proof;
  assert_bool "not satisfied" (not (E.satisfied r));
  assert_equal [E.Passing] (result r "warm").reasons;
  List.iter (fun id -> assert_equal [E.Missing] (result r id).reasons) ["cold";"recovery"];
  List.iter (fun id -> assert_equal [2] (result r id).breaches) ["scan";"reads";"writes";"rate"];
  assert_equal r (evaluate a (List.rev failing));
  let recovery ns = result (evaluate a [row "recovery" ns]) "recovery" in
  assert_equal [E.Noisy;E.Failing] (recovery ["80";"130";"80"]).reasons;
  assert_equal [E.Noisy] (recovery ["80";"95";"80"]).reasons;
  let passing = [warm;row "cold" ["40";"50";"55"];row "scan" ["90";"100";"90"];
    row "reads" ["12";"14";"12"];row "writes" ["95";"100";"95"];
    row "rate" ["105";"100";"101"];row "recovery" ["80";"90";"80"]] in
  let accepted = evaluate a passing in
  assert_equal 7 (List.length accepted.results);
  assert_bool "all pass" (E.satisfied accepted);
  assert_bool "malformed extra blocks" (not (E.satisfied (evaluate a ("null"::passing))))

let () = run_test_tt_main ("workload" >::: [
  "case_dispersion" >:: case_dispersion;
  "case_partial_report" >:: case_partial_report;
  "case_demo" >:: case_demo;
  "case_offered" >:: case_offered;
  "case_compare" >:: case_compare;
  "case_distinct_metrics" >:: case_distinct_metrics;
  "case_ambiguous_identity" >:: case_ambiguous_identity;
  "case_attempt" >:: case_attempt;
  "case_partition" >:: case_partition;
  "case_decode" >:: case_decode;
  "case_required" >:: case_required;
])
