(* The child reports observations, never its own session or model identity. *)
open Json_decode

type finding = { severity:string; rule:string; mechanical:bool; owner_class:bool; detail:string }
type source = { path:string; first:int; last:int; excerpt:string }
type run = { command:string; exit:int; output:string; receipt:string }
type proof = Source of source | Run of run
type challenge = {
  role:Backpack.grade_role; binding:string; verdict:string; findings:finding list;
  assumption:string; probe:string; observation:string; proof:proof; uncertainty:string;
}

let exact name = field name (with_check (fun s -> String.trim s <> "")
  (fun _ -> name ^ " cannot be blank") (string ~field:name))
let number name = field name (int ~field:name)
let flag name = field name (bool ~field:name)
let choice name valid = field name (one_of_strings ~field:name ~valid)
let role : Backpack.grade_role Json_decode.t =
  let* name = choice "role" Backpack.valid_grade_roles in
  match Backpack.grade_role_of_string name with Some r -> succeed r | None -> fail "unexpected_role"

let finding : finding Json_decode.t = strict_object ~scope:"finding"
  ~allowed:["severity";"rule";"mechanical";"owner_class";"detail"]
  (let+ severity = choice "severity" ["critical";"major";"minor"]
   and+ rule = exact "rule" and+ mechanical = flag "mechanical"
   and+ owner_class = flag "owner_class" and+ detail = exact "detail" in
   {severity; rule; mechanical; owner_class; detail})

let proof : proof Json_decode.t =
  let* kind = choice "kind" ["source";"run"] in
  if kind = "source" then strict_object ~scope:"source"
    ~allowed:["kind";"path";"first";"last";"excerpt"]
    (let+ path = exact "path" and+ first = number "first" and+ last = number "last"
     and+ excerpt = exact "excerpt" in Source {path;first;last;excerpt})
  else strict_object ~scope:"run" ~allowed:["kind";"command";"exit";"output";"receipt"]
    (let+ command = exact "command" and+ exit = number "exit" and+ output = exact "output"
     and+ receipt = exact "receipt" in Run {command;exit;output;receipt})

let challenge : challenge Json_decode.t = strict_object ~scope:"challenge"
  ~allowed:["role";"binding";"verdict";"findings";"assumption";"probe";"observation";"proof";"uncertainty"]
  (let+ role = role and+ binding = exact "binding" and+ verdict = choice "verdict" ["ship";"needs_fix"]
   and+ findings = field "findings" (list_items ~field:"findings" (fun _ -> finding))
   and+ assumption = exact "assumption" and+ probe = exact "probe"
   and+ observation = exact "observation" and+ proof = field "proof" proof
   and+ uncertainty = exact "uncertainty" in
   {role;binding;verdict;findings;assumption;probe;observation;proof;uncertainty})

type dispatch = { specialist:Backpack.grade_role; model:string; digest:string; child:string }
type result_entry = { child_id:string; brief_digest:string; answer:challenge }
type packet = { binding_id:string; results:result_entry list }

let entry : result_entry Json_decode.t = strict_object ~scope:"result" ~allowed:["child_id";"brief_digest";"answer"]
  (let+ child_id = exact "child_id" and+ brief_digest = exact "brief_digest"
   and+ answer = field "answer" challenge in {child_id;brief_digest;answer})
let decode : packet Json_decode.t = strict_object ~scope:"results" ~allowed:["binding";"results"]
  (let+ binding_id = exact "binding" and+ results = field "results" (list_items ~field:"results" (fun _ -> entry)) in
   {binding_id;results})

(* A line range excludes its final delimiter; keep whitespace and interior newlines. *)
let matches_source ~blob s =
  s.first > 0 && s.last >= s.first &&
  match blob s.path with
  | None -> false
  | Some bytes ->
      let lines = String.split_on_char '\n' bytes in
      let count = List.length lines - Bool.to_int (String.ends_with ~suffix:"\n" bytes) in
      s.last <= count &&
      (List.mapi (fun i line -> if i+1 >= s.first && i+1 <= s.last then Some line else None) lines
       |> List.filter_map Fun.id |> String.concat "\n") = s.excerpt

let valid_rule role f =
  let scoped prefix = String.starts_with ~prefix f.rule && String.length f.rule > String.length prefix in
  match role with
  | Backpack.Craft -> scoped "craft."
  | Red_chair -> scoped "red-chair."
  | Correctness -> not (scoped "craft." || scoped "red-chair.")

let duplicate xs = List.length (List.sort_uniq compare xs) <> List.length xs

let acceptance_diagnostics ~expected ~observed =
  if List.sort String.compare expected = List.sort String.compare observed then []
  else
    let missing =
      List.filter (fun c -> not (List.mem c observed)) expected
      |> List.sort_uniq String.compare
      |> List.map (fun c -> "missing acceptance: " ^ c) in
    let unexpected =
      List.filter (fun c -> not (List.mem c expected)) observed
      |> List.sort_uniq String.compare
      |> List.map (fun c -> "unexpected acceptance: " ^ c) in
    let dupes =
      Util.duplicate_strings expected @ Util.duplicate_strings observed
      |> List.sort_uniq String.compare
      |> List.map (fun c -> "duplicate acceptance: " ^ c) in
    missing @ unexpected @ dupes

let verify ~binding ~desk ~dispatch ~previous ~blob ~captured packet =
  let roles = List.map (fun r -> r.answer.role) packet.results in
  let expected = List.map (fun d -> d.specialist) dispatch in
  let children = List.map (fun d -> d.child) dispatch in
  let valid r =
    let a = r.answer in
    List.exists (fun d -> d.specialist = a.role && d.child = r.child_id && d.digest = r.brief_digest) dispatch
    && a.binding = desk && List.for_all (valid_rule a.role) a.findings
    && match a.proof with
       | Source s -> matches_source ~blob s
       | Run run -> a.role = Backpack.Correctness && captured run in
  if packet.binding_id <> binding then Error "invalid_proof"
  else if duplicate roles || duplicate expected || duplicate children ||
          duplicate (List.map (fun r -> r.child_id) packet.results) then Error "duplicate"
  else if List.exists (fun child -> List.mem child previous) children then Error "replay"
  else if List.exists (fun role -> not (List.mem role expected)) roles then Error "unexpected_role"
  else if not (List.mem Backpack.Correctness expected) || List.length roles <> List.length expected then Error "missing"
  else if not (List.for_all valid packet.results) then Error "invalid_proof"
  else Ok (List.map (fun r -> r.answer) packet.results)

(* Policy input is a revision-bound reader. Missing and unreadable are distinct. *)
module Basis = struct
  open Syntax.Result_syntax
  type request = {
    repo:string; quest:string; node:string; commit:string; cycle:int; revision:string;
    quest_type:string; node_type:string; kind:Store.node_kind; lane:string;
    declaration_digest:string option; mechanical_from:int option; executable_digest:string;
  }
  type rule_policy = { owners:string list; severities:(string * string) list }

  (* Keep every declaration: the same ID can appear in both stack and grading.
     A second declaration must never shadow an owner requirement. *)
  let rule_policy = function
    | None -> {owners=[]; severities=[]}
    | Some (doc:Context_spec.t) ->
        let open Context_spec in
        let rules = doc.rules.rc_rules @
          (match doc.grading with None -> [] | Some g -> g.gc_rules) in
        let owners = List.filter_map (fun r ->
          if r.r_owner_class || r.r_enforcement = "owner_signoff" then Some r.r_id else None) rules in
        let craft = match doc.craft with None -> [] | Some c ->
          List.map (fun r -> r.cr_id, r.cr_severity) c.crc_rules in
        {owners; severities=craft @ List.map (fun r -> r.r_id, r.r_severity) rules}

  type review = {
    policy:rule_policy;
    request:request; gate:string; full_gate:string; is_tail:bool;
    review_lane:string; roles:Backpack.role_map;
    acceptance:string list; approved:Blueprint.binding; required:Workload.obligation list;
    contract_digest:string; differences:string list;
  }
  type t = Skip of Store.knobs | Review of Store.knobs * review

  let park path = Error ["untrusted_policy: " ^ path]
  let require path = function None -> park path | Some x -> Ok x
  let bytes = Option.map (fun (b:Blueprint.blob) -> b.bytes)
  let checked read revision path =
    let* blob = read revision path in
    match blob with
    | Some (b:Blueprint.blob) when b.revision <> revision || b.repo_path <> path ||
        not (List.mem b.mode ["100644";"100755"]) -> park path
    | _ -> Ok blob

  let scope r manifest read = function
    | None -> Ok ([], Blueprint.Unpinned, [])
    | Some ((spec:Quest_spec.t),(n:Quest_spec.node_spec)) ->
        if spec.home_repo <> "" && spec.home_repo <> manifest.Backpack.repo then park "repo mismatch"
        else
          let* blob, pins = match Quest_spec.quest_pin spec.chapters with
            | None -> Ok (None, [])
            | Some pin ->
                let path = Layout.quest_dir r.quest ^ "/" ^ pin.path in
                let+ blob = read path in blob, [path,blob] in
          let* approved = Quest_spec.resolve_blueprint ~quest:r.quest ~revision:r.revision ~blob spec in
          Ok (n.acceptance.prove_by.pb_cmds, approved, pins)

  let required_for_node ~quest ~node approved =
    let* all = Workload.required ~approved:[quest,approved] in
    match approved with
    | Blueprint.Unpinned -> Ok []
    | Pinned resolved ->
        let+ local = Blueprint.obligations ~node resolved in
        List.filter (fun (o:Workload.obligation) ->
          List.exists (fun (b:Blueprint.obligation) -> b.key = o.key) local) all

  let fingerprint r files =
    let versions = List.map (fun (p:Engineering_catalog.pack) -> p.id, p.version)
      Engineering_catalog.builtins in
    let inputs = List.map (fun (path,b) -> path, Option.map
      (fun (x:Blueprint.blob) -> x.mode, Blueprint.sha256 x.bytes) b) files in
    let json = `List [
      `String r.repo; `String r.quest; `String r.node; `String r.revision;
      `String r.commit; `Int r.cycle; `String r.executable_digest;
      `String r.lane; `String (Store.node_kind_to_string r.kind);
      (match r.mechanical_from with None -> `Null | Some cycle -> `Int cycle);
      `Assoc (List.map (fun (k,v) -> k,`Int v) versions);
      `Assoc (List.map (fun (p,b) -> p, match b with None -> `Null
        | Some (mode,hash) -> `List [`String mode;`String hash]) inputs)] in
    Blueprint.sha256 (Yojson.Safe.to_string json)

  (* Pure tier gate resolution shared across Basis.resolve, Review.producers,
     and Brief.inputs. Bookless quests and non-intermediate nodes stay on full
     execution.gate; intermediate Code nodes use execution.fast_gate when set. *)
  let resolve_tier_gate (cfg : Backpack.t) ~is_tail =
    match cfg.execution_gate with
    | None -> None
    | Some full_gate ->
        if is_tail then Some full_gate
        else Some (Option.value ~default:full_gate cfg.execution_fast_gate)

  let resolve_node_gate (cfg : Backpack.t) declaration =
    let is_tail =
      match declaration with
      | Some (spec, (n : Quest_spec.node_spec)) when n.kind = Store.Code ->
          Quest_spec.is_tail_code_node spec n.id
      | _ -> true in
    Option.map (fun gate -> (gate, is_tail)) (resolve_tier_gate cfg ~is_tail)

  let resolve ~read r =
    if not (Code_lookup_io.object_id r.revision && Code_lookup_io.object_id r.commit &&
            Blueprint.valid_digest r.executable_digest) || r.repo = "" || r.cycle < 1
    then park "missing identity" else
    let approved_file = checked read r.revision in
    let plan_path = Store.plan_path ~quest_type:r.quest_type ~node_type:r.node_type in
    let* plan = approved_file plan_path in
    let* raw = require plan_path (bytes plan) in
    let* knobs = Store.approved_knobs raw in
    let path = Store.quest_json_path r.quest in
    let* book = approved_file path in
    let* declaration = match bytes book, r.declaration_digest with
      | None, None -> Ok None
      | Some raw, Some digest when digest = Blueprint.sha256 raw ->
          let* spec = Quest_spec.parse_string raw in
          let* n = require "unreviewed correction" (Quest_spec.find_node spec r.node) in
          if spec.quest = r.quest && spec.goal_type = r.quest_type && n.kind = r.kind &&
             n.lane = r.lane && Store.canon_node_id n.id = Store.canon_node_id r.node
          then Ok (Some (spec,n)) else park "declaration mismatch"
      | _ -> park "unreviewed scope" in
    if not knobs.grade_required || r.kind <> Store.Code then Ok (Skip knobs) else
    let* manifest = approved_file Layout.manifest_file in
    let* raw = require Layout.manifest_file (bytes manifest) in
    let* cfg = Backpack.parse raw |> Result.map_error (fun e -> [e]) in
    let* full_gate = require "gate" cfg.execution_gate in
    let* gate, is_tail = require "gate" (resolve_node_gate cfg declaration) in
    let* context = approved_file Layout.repo_context_file in
    let* policy = match bytes context with
      | None -> Ok (rule_policy None)
      | Some raw ->
          let+ doc = Context_spec.parse_string ~expected_repo:cfg.repo raw in
          rule_policy (Some doc) in
    let* acceptance, approved, pins = scope r cfg approved_file declaration in
    let* required = required_for_node ~quest:r.quest ~node:r.node approved in
    let review_lane = if r.cycle >= 2 && r.mechanical_from = Some (r.cycle - 1)
      then "mechanical_delta" else r.lane in
    let roles = Backpack.graders_for_lane ~graders:cfg.execution_graders review_lane in
    if String.trim gate = "" || not (List.mem r.lane ["standard";"micro";"high-blast-radius"]) ||
       not (List.mem_assoc Backpack.Correctness roles) then park "gate or roster" else
    let files = [plan_path,plan; Layout.manifest_file,manifest; Layout.repo_context_file,context;
                 path,book] @ pins in
    let changed (path,original) =
      match checked read r.commit path with
      | Ok candidate -> Option.map (fun (b:Blueprint.blob) -> b.mode,b.bytes) candidate <>
                        Option.map (fun (b:Blueprint.blob) -> b.mode,b.bytes) original
      | Error _ -> true in
    let differences = List.filter changed files |> List.map fst in
    Ok (Review (knobs,{request=r;policy;gate;full_gate;is_tail;review_lane;roles;acceptance;approved;required;
                       contract_digest=fingerprint r files;differences}))
end

let workload_json (report:Workload_evidence.report) =
  let open Workload_evidence in
  let number = function Count i -> `Int i | Measure x -> `Float x in
  let sample (s:sample) = `Assoc ["repeat",`Int s.repeat;"baseline",number s.baseline;
    "candidate",number s.candidate;"compared",number s.compared] in
  let check (c:check_result) =
    let q,k,id = c.key in
    `Assoc ["quest",`String q;"component",`String k;"check",`String id;
      "samples",`List (List.map sample c.samples);
      "breaches",`List (List.map (fun i -> `Int i) c.breaches)] in
  `List (List.map check report.results)

type decision = {
  workload_report:Workload_evidence.report;
  outcome:string; verification:string; rules:string list; all_mechanical:bool;
}
type refusal = Owner_class of string list | Invalid_proof of string list

let evaluate_workload ~expected ~required raw =
  let open Workload_evidence in
  let submission = match_attempt ~expected ~required raw in
  let results, errors = List.map evaluate_check submission.checks |> List.split in
  {results;invalid_proof=submission.invalid_proof @ List.concat errors}

let workload_errors (report:Workload_evidence.report) =
  let open Workload_evidence in
  let defects = List.map (fun d -> d.path ^ ": " ^ match d.reason with
    | Commit_mismatch -> "commit_mismatch" | Invalid msg -> msg) report.invalid_proof in
  let incomplete = List.concat_map (fun c ->
    let q,k,id = c.key in
    List.filter_map (function Missing -> Some (q^"/"^k^"/"^id^": missing")
      | Noisy -> Some (q^"/"^k^"/"^id^": noisy") | _ -> None) c.reasons) report.results in
  defects @ incomplete

let aggregate ~support_errors ~(policy:Basis.rule_policy) ~roles ~acceptance ~checks ~gate_passed ~required ~expected ~workload answers =
  let report = evaluate_workload ~expected ~required workload in
  let findings = List.concat_map (fun a -> a.findings) answers in
  let owner = List.exists (fun f ->
    f.owner_class || List.mem (String.trim f.rule) policy.owners) findings in
  let classification_errors = List.filter_map (fun f ->
    let id = String.trim f.rule in
    if id <> f.rule then Some ("invalid rule: " ^ f.rule)
    else if List.exists (fun (key,severity) -> key = id && severity <> f.severity) policy.severities
    then Some ("severity mismatch: " ^ id) else None) findings in
  let blocking f = List.mem f.severity ["critical";"major"] in
  let blockers = List.filter blocking findings in
  let consistent a = a.verdict = (if List.exists blocking a.findings then "needs_fix" else "ship") in
  let roster = List.map (fun a -> a.role) answers in
  let acceptance_errors =
    acceptance_diagnostics ~expected:acceptance ~observed:(List.map fst checks) in
  let errors = List.filter_map Fun.id [
    (if List.mem Backpack.Correctness roles && not (duplicate roles) &&
        List.sort compare roles = List.sort compare roster then None else Some "roster");
    (if List.for_all consistent answers then None else Some "inconsistent verdict");
    (if required = [] && workload <> None then Some "unexpected workload" else None)
  ] @ acceptance_errors @ classification_errors @ workload_errors report @ support_errors in
  if owner || errors <> [] then
    let breaches = List.filter_map (fun (c:Workload_evidence.check_result) ->
      let q,k,id = c.key in
      if c.breaches = [] then None else Some (q^"/"^k^"/"^id^": breach")) report.results in
    let diagnostics = errors @ breaches in
    Error (if owner then Owner_class diagnostics else Invalid_proof diagnostics)
  else
    let passed = gate_passed && List.for_all snd checks && Workload_evidence.satisfied report in
    Ok { workload_report=report; outcome=(if passed && blockers=[] then "ship" else "needs_fix");
         verification=(if passed then "pass" else "fail");
         rules=List.map (fun f -> f.rule) findings |> List.sort_uniq String.compare;
         all_mechanical=passed && blockers<>[] && List.for_all (fun f -> f.mechanical) blockers }

let assert_flags d ~verdict ~verify ~mechanical ~rules =
  let agrees expected = function None -> true | Some v -> v = expected in
  if agrees d.outcome verdict && agrees d.verification verify &&
     (not mechanical || d.all_mechanical) && agrees d.rules (Option.map (List.sort String.compare) rules)
  then Ok d else Error (Invalid_proof ["aggregate mismatch"])

(* Collection and verification use different files. The caller's index never
   supplies hashes or child IDs; the coordinator seals the exact bytes. *)
module Observations = struct
  type index = { version:int; binding:string; commit:string; results:string list;
                 captures:string; workload:string option }
  let index : index Json_decode.t = strict_object ~scope:"evidence"
    ~allowed:["version";"binding";"commit";"results";"captures";"workload"]
    (let+ version = number "version" and+ binding = exact "binding" and+ commit = exact "commit"
     and+ results = string_list_field ~allow_empty:false "results"
     and+ captures = exact "captures" and+ workload = opt_field "workload" (string ~field:"workload") in
     {version;binding;commit;results;captures;workload})

  type capture = { command:string; exit:int; output:string; checks:string list; probe:bool }
  let capture : capture Json_decode.t = strict_object ~scope:"capture" ~allowed:["command";"exit";"output";"checks";"probe"]
    (let+ command = exact "command" and+ exit = number "exit"
     and+ output = field "output" (string ~field:"output")
     and+ checks = string_list_field ~allow_empty:true "checks" and+ probe = flag "probe" in
     {command;exit;output;checks;probe})
  let captures : (string * string * string * Yojson.Safe.t * capture list) Json_decode.t = strict_object ~scope:"captures"
    ~allowed:["binding";"child_id";"head";"receipt_override";"runs"]
    (let+ id = exact "binding" and+ child = exact "child_id" and+ head = exact "head"
     and+ override = field "receipt_override" value
     and+ runs = field "runs" (non_empty_list ~field:"runs" (fun _ -> capture)) in
     id,child,head,override,runs)

  let retained names =
    let digest name = field name (with_check Blueprint.valid_digest
      (fun _ -> "invalid digest: " ^ name) (string ~field:name)) in
    let files = List.fold_right (fun name rest ->
      let+ hash = digest name and+ rest = rest in (name,hash)::rest) names (succeed []) in
    strict_object ~scope:"retained" ~allowed:["binding";"files"]
      (let+ id = exact "binding" and+ hashes = field "files"
        (strict_object ~scope:"files" ~allowed:names files) in id,hashes)

  let result_name d = Backpack.grade_role_to_string d.specialist ^ ".json"
  let result_names launches = List.map result_name launches
  let references ~required launches idx =
    let names = result_names launches in
    let workload = if required = [] then [] else ["workload.json";"measurements.json"] in
    if duplicate (idx.captures::idx.results @ Option.to_list idx.workload) then Error ["duplicate"]
    else if idx.version <> 1 || idx.captures <> "captures.json" ||
            idx.workload <> List.nth_opt workload 0 then Error ["invalid_proof"]
    else if List.exists (fun name -> not (List.mem name names)) idx.results then Error ["unexpected_role"]
    else if List.length names <> List.length idx.results then Error ["missing"]
    else Ok ("dispatch.json"::"captures.json"::names @ workload)

  type receipt = { header:string; delta:string; na:string option; green:string option }
  let receipt_result expected (c:capture) =
    let bad = Error ["incomplete or inconsistent receipt"] in
    let detail prefix s = String.starts_with ~prefix s && String.ends_with ~suffix:")" s &&
      String.length s > String.length prefix + 1 in
    match String.split_on_char '\n' c.output with
    | [header;gate;red;delta;""] when header = expected.header && delta = expected.delta ->
        (match String.split_on_char ' ' gate with
         | "check-full:"::rc::summary when String.trim (String.concat " " summary) <> "" ->
             let code = List.init 256 (fun n -> "rc=" ^ string_of_int n) in
             let failed = detail "red-first: FAIL (" red in
             let valid = match expected.na with
               | Some why -> red = "red-first: n/a (" ^ why ^ ")"
               | None -> failed || (match expected.green with
                 | None -> detail "red-first: red (" red
                 | Some why -> red = "red-first: green (" ^ why ^ ")") in
             let pass = rc = "rc=0" && not failed in
             if valid && List.mem rc code && c.exit = (if pass then 0 else 1)
             then Ok pass else bad
         | _ -> bad)
    | _ -> bad

  let gate_result ~command ~receipt (gate:capture) =
    if gate.command <> command || gate.exit < 0 || gate.exit > 255 then Error ["gate command or exit"]
    else match receipt with
      | None -> Ok (gate.exit = 0)
      | Some expected -> receipt_result expected gate

  (* Independently captured samples include the applied load and environment.
     Recovery observations also need ordered timestamps for each side. *)
  let timing : (int * int) Json_decode.t = strict_object ~scope:"timing" ~allowed:["start_ms";"recovered_ms"]
    (let+ start = number "start_ms" and+ recovered = number "recovered_ms" in start,recovered)
  let measurement : (Workload.key * Yojson.Safe.t * (int * int) option * (int * int) option) Json_decode.t = strict_object ~scope:"measurement"
    ~allowed:["quest";"component";"check";"pair";"baseline_time";"candidate_time"]
    (let+ key = Workload_evidence.series_key and+ pair = field "pair" value
     and+ base = opt_field "baseline_time" timing and+ candidate = opt_field "candidate_time" timing in
     key,pair,base,candidate)
  let measurements : (string * (Workload.key * Yojson.Safe.t * (int * int) option * (int * int) option) list) Json_decode.t = strict_object ~scope:"measurements" ~allowed:["binding";"samples"]
    (let+ id = exact "binding" and+ samples = field "samples"
      (list_items ~field:"samples" (fun _ -> measurement)) in id,samples)

  let recovery (d:Blueprint.check) (side:Workload_evidence.side) time =
    match d.workload.phase,d.metric.name,time with
    | (Recovery,_,None | _,Recovery_time,None) -> false
    | _,_,None -> true
    | _,metric,Some (start,stop) -> start >= 0 && stop > start &&
        (metric <> Recovery_time || side.value = Workload_evidence.Measure (float_of_int (stop-start)))

  open Syntax.Result_syntax
  let rec traverse f = function
    | [] -> Ok []
    | x::xs -> let* y = f x in let+ ys = traverse f xs in y::ys

  let support ~binding ~required raw observations =
    let* env = Workload_evidence.decode raw in
    let* series = traverse Workload_evidence.decode_series env.series in
    let* id,samples = run_string measurements observations in
    let pairs = List.concat_map (fun (s:Workload_evidence.series) ->
      List.map (fun pair -> s.key,pair) s.pairs) series in
    let valid (key,raw,base,candidate) =
      match List.find_opt (fun (o:Workload.obligation) -> o.key = key) required with
      | None -> false
      | Some o ->
          match Workload_evidence.decode_pair o.definition.metric raw with
          | Error _ -> false
          | Ok p -> recovery o.definition p.baseline base && recovery o.definition p.candidate candidate in
    if id = binding && List.sort compare pairs =
        List.sort compare (List.map (fun (key,pair,_,_) -> key,pair) samples)
       && List.for_all valid samples then Ok ()
    else Error ["missing workload observations or recovery timing"]

  let collect ~read ~hashes =
    traverse (fun (name,hash) ->
      let* bytes = read name in
      if Blueprint.sha256 bytes <> hash then Error ["altered " ^ name]
      else Ok (name,bytes)) hashes

  let unpack ~files ~binding ~commit ~launches =
    let* results = traverse (fun d ->
      let raw = List.assoc (result_name d) files in
      let* answer = run_string challenge raw in
      if answer.role <> d.specialist then Error ["unexpected_role"]
      else Ok {child_id=d.child;brief_digest=d.digest;answer}) launches in
    let* id,child,head,override,runs = run_string captures (List.assoc "captures.json" files) in
    if head <> commit then Error ["commit_mismatch"]
    else if id <> binding || override <> `Null || not (List.exists (fun d ->
      d.specialist = Backpack.Correctness && child = d.child) launches) then Error ["capture attribution"]
    else Ok ({binding_id=binding;results},runs)

  let covers_gate ~gate check =
    check = gate || check = "opam exec -- " ^ gate

  let mandatory ~gate ~command ~acceptance runs =
    let applicable (c:capture) =
      List.filter (fun check -> check = c.command ||
        (c.command = command && covers_gate ~gate check)) acceptance in
    let run_errors (c:capture) =
      let exit_err =
        if c.exit >= 0 && c.exit <= 255 then []
        else ["invalid acceptance exit: " ^ c.command] in
      exit_err @ acceptance_diagnostics ~expected:(applicable c) ~observed:c.checks in
    let executions = List.filter (fun (c:capture) -> applicable c <> []) runs in
    let dup_cmds =
      Util.duplicate_strings (List.map (fun (c:capture) -> c.command) executions)
      |> List.map (fun cmd -> "duplicate acceptance: " ^ cmd) in
    let errors =
      List.concat_map run_errors runs @ dup_cmds |> List.sort_uniq String.compare in
    if errors <> [] then Error errors
    else Ok (List.concat_map (fun (c:capture) -> List.map (fun k -> k,c.exit = 0) c.checks) runs)

  (* check-changed uses shell globs: '*' crosses directory separators. *)
  let suite_selected ~table paths =
    let matches glob =
      let parts = String.split_on_char '*' glob |> List.map Str.quote in
      let pattern = Str.regexp (String.concat ".*" parts ^ "$") in
      glob <> "-" && List.exists (fun p -> Str.string_match pattern p 0) paths in
    try
      let rows = Suites.parse_table ~file:"test/suites.tsv" table in
      if List.exists (fun (r:Suites.row) -> String.contains r.paths '[' || String.contains r.paths '?') rows
      then Error ["unsupported suite glob"] else
      Ok (List.exists (fun (r:Suites.row) -> r.tier = "unit" ||
        List.exists matches (String.split_on_char ',' r.paths)) rows)
    with Suites.Table_error msg -> Error [msg]

  let inspect ~binding ~desk ~blob ~previous ~launches ~packet ~runs ~(review:Basis.review) ~command ~receipt =
    let captured (r:run) = List.exists (fun (c:capture) ->
      r.command = c.command && r.exit = c.exit && r.output = c.output &&
      r.receipt = Blueprint.sha256 c.output) runs in
    let* answers = verify ~binding ~desk ~dispatch:launches ~previous
      ~blob ~captured packet |> Result.map_error (fun msg -> [msg]) in
    match runs with
    | [] -> Error ["missing"]
    | gate::others ->
        let* passed = gate_result ~command ~receipt gate in
        let* checks = mandatory ~gate:review.gate ~command ~acceptance:review.acceptance runs in
        if List.exists (fun (c:capture) -> c.command = command || covers_gate ~gate:review.gate c.command) others ||
           not (List.exists (fun (c:capture) -> c.probe) others)
        then Error ["invalid acceptance or missing probe"] else
        Ok (answers,passed,checks)
end
