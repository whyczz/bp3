(* Synthetic samples, supplied by the caller, never inferred from a read. *)
open Bp3.Taste
open Descriptor
open Preview

let message = Record ("message", Field ("parent", Text, Field ("text", Text, End)))
let topics = List (List Text)
let vocabulary = { version = 1; labels = ["lifts"; "unknown"] }

let cap : Descriptor.t = {
  name = "cap.topics"; version = 1; purpose = "suggest topics per thought";
  event = "committed"; projection = "messages"; review = "correct_topics";
  input = Shape (List message); context = Shape (Optional Text);
  proposal = Shape topics; answer = Shape topics; vocabulary; exclusions = []
}

let coach : Descriptor.t = {
  name = "esc3.coach"; version = 1; purpose = "suggest a next step";
  event = "advice_requested"; projection = "day"; review = "feedback";
  input = Shape Text; context = Shape (Optional Text); proposal = Shape Text;
  answer = Shape Text; vocabulary = { version = 1; labels = [] }; exclusions = []
}

(* Membership and set semantics belong to this compiled host, not Descriptor. *)
let valid ids =
  List.for_all (fun id -> List.mem id vocabulary.labels) ids &&
  List.length (List.sort_uniq String.compare ids) = List.length ids

let same_topics a b =
  valid a && valid b && List.sort String.compare a = List.sort String.compare b

let cap_preview draft =
  let bindings = {
    events = ["committed"]; projection = "messages"; review = "correct_topics";
    input = List message; context = Optional Text; proposal = topics; answer = topics;
    vocabulary
  } in
  let memo = "squats;misc" in
  let messages = String.split_on_char ';' memo |> List.map (fun s -> "M", (s, ())) in
  let preview proposal expected =
    assert (List.length proposal = List.length messages && List.for_all valid proposal);
    assert (Option.fold ~none:true ~some:(fun sets ->
      List.length sets = List.length messages && List.for_all valid sets) expected);
    let sample = { input = messages; context = None; proposal; expected } in
    match check ~draft ~bindings ~sample with
    | Ok (Ready { definition; simulated }) -> Result.get_ok (encode definition), simulated
    | _ -> failwith "Cap preview not ready"
  in
  assert (same_topics ["lifts"; "unknown"] ["unknown"; "lifts"]);
  assert (not (valid ["lifts"; "lifts"]) && not (valid ["missing"]));
  assert (valid [] && not (same_topics [] ["unknown"]));
  let raw, first = preview [["lifts"]; ["unknown"]] (Some [[]; ["lifts"]]) in
  let again, second = preview [[]; []] None in
  assert (raw = again && first <> second);
  assert (first = {|{"input":[{"parent":"M","text":"squats"},{"parent":"M","text":"misc"}],"context":null,"proposal":[["lifts"],["unknown"]]}|});
  raw

let coach_preview draft =
  let bindings = {
    events = ["day_read"]; projection = "day"; review = "feedback";
    input = Text; context = Optional Text; proposal = Text; answer = Text;
    vocabulary = coach.vocabulary
  } in
  let sample = { input = "walked"; context = None; proposal = "rest"; expected = None } in
  assert (check ~draft ~bindings ~sample:{ sample with proposal = "\255" }
          = Error Invalid_sample_utf8);
  match check ~draft ~bindings ~sample with
  | Ok (Blocked { definition; change = Add_event "advice_requested"; simulated = Some s }) ->
      let bindings = { bindings with events = ["day_read"; "advice_requested"] } in
      (match check ~draft ~bindings ~sample with
       | Ok (Ready r) when r.definition = definition && r.simulated = s ->
           Result.get_ok (encode definition)
       | _ -> failwith "adding the hook did not unblock the same draft")
  | _ -> failwith "day_read is not advice_requested"

let () =
  let a, b = match Array.to_list Sys.argv with
    | [_] -> cap, coach
    | [_; a; b] -> Result.get_ok (decode a), Result.get_ok (decode b)
    | _ -> failwith "expected two definitions"
  in
  assert (a = cap && b = coach);
  let cap_wire = cap_preview a and coach_wire = coach_preview b in
  assert (cap_wire = Result.get_ok (encode cap) && coach_wire = Result.get_ok (encode coach));
  Printf.printf "%s\n%s\n" cap_wire coach_wire
