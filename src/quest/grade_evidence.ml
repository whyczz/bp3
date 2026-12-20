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
