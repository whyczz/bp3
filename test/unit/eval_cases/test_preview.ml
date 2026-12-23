open OUnit2
open Bp3.Taste
open Descriptor
open Preview

let draft : Descriptor.t = {
  name = "esc3.coach"; version = 1; purpose = "suggest a next step";
  event = "advice_requested"; projection = "day"; review = "feedback";
  input = Shape Text; context = Shape (Optional Text); proposal = Shape Text;
  answer = Shape Text; vocabulary = { version = 1; labels = [] }; exclusions = []
}

let bindings = {
  events = ["day_read"]; projection = "day"; review = "feedback";
  input = Text; context = Optional Text; proposal = Text; answer = Text;
  vocabulary = draft.vocabulary
}

let sample = { input = "walked"; context = None; proposal = "rest"; expected = Some "secret" }
let example = {|{"input":"walked","context":null,"proposal":"rest"}|}

let hook _ =
  assert_equal
    (Ok (Blocked { definition = draft; change = Add_event "advice_requested";
                   simulated = Some example }))
    (check ~draft ~bindings ~sample);
  let bindings = { bindings with events = [draft.event] } in
  let preview sample = check ~draft ~bindings ~sample in
  assert_equal (Ok (Ready { definition = draft; simulated = example })) (preview sample);
  assert_equal (preview sample) (preview { sample with expected = None });
  let other = { sample with input = "read"; expected = Some "other" } in
  let wire s = match preview s with
    | Ok (Ready { definition; simulated }) -> Result.get_ok (encode definition), simulated
    | _ -> assert_failure "not ready"
  in
  let raw, a = wire sample and again, b = wire other in
  assert_equal (Result.get_ok (encode draft)) raw;
  assert_equal raw again;
  assert_bool "illustrations must use the supplied input" (a <> b)

let sample_encoding _ =
  let draft = { draft with input = Shape (List Text) } in
  let bindings = { bindings with input = List Text } in
  let bad = { sample with input = ["ok"; "\255"] } in
  let good = { sample with input = ["ok"]; expected = Some "\255" } in
  List.iter (fun events ->
    let bindings = { bindings with events } in
    assert_equal (Error Invalid_sample_utf8) (check ~draft ~bindings ~sample:bad);
    assert_equal (check ~draft ~bindings ~sample:{ good with expected = None })
      (check ~draft ~bindings ~sample:good))
    [[]; [draft.event]]

let refusals _ =
  let blocked draft change =
    assert_equal (Ok (Blocked { definition = draft; change; simulated = None }))
      (check ~draft ~bindings ~sample)
  in
  blocked { draft with projection = "other" } (Bind_projection "other");
  blocked { draft with review = "unavailable" } (Bind_review "unavailable");
  blocked { draft with input = Shape (List Text) } (Match_shape "input");
  blocked { draft with context = Shape Text } (Match_shape "context");
  blocked { draft with proposal = Shape (Optional Text) } (Match_shape "proposal");
  blocked { draft with answer = Shape (List Text) } (Match_shape "answer");
  let vocabulary = { draft.vocabulary with version = 2 } in
  blocked { draft with vocabulary } (Match_vocabulary vocabulary);
  match check ~draft:{ draft with event = ""; version = 0 } ~bindings ~sample with
  | Error (Invalid_draft (Invalid_descriptor [_; _])) -> ()
  | _ -> assert_failure "validate before looking for a hook"

let () = run_test_tt_main ("preview" >::: [
  "hook" >:: hook; "refusals" >:: refusals; "encoding" >:: sample_encoding
])
