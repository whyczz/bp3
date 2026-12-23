open Descriptor

type ('i, 'c, 'p, 'a) bindings = {
  events : string list;
  projection : string;
  review : string;
  input : 'i shape;
  context : 'c shape;
  proposal : 'p shape;
  answer : 'a shape;
  vocabulary : vocabulary;
}

type ('i, 'c, 'p, 'a) sample = {
  input : 'i;
  context : 'c;
  proposal : 'p;
  expected : 'a option;
}

type change =
  | Add_event of string
  | Bind_projection of string
  | Bind_review of string
  | Match_shape of string
  | Match_vocabulary of vocabulary

type error = Invalid_draft of Descriptor.error | Invalid_sample_utf8

type outcome =
  | Ready of { definition : t; simulated : string }
  | Blocked of { definition : t; change : change; simulated : string option }

let rec render : type a. a shape -> a -> Yojson.Safe.t = fun shape x ->
  match shape with
  | Text -> `String x
  | List item -> `List (List.map (render item) x)
  | Optional item -> (match x with None -> `Null | Some v -> render item v)
  | Record (_, fields) -> `Assoc (render_fields fields x)
and render_fields : type a. a fields -> a -> (string * Yojson.Safe.t) list =
  fun fields x -> match fields with
  | End -> []
  | Field (name, shape, rest) ->
      let v, xs = x in
      (name, render shape v) :: render_fields rest xs

let mismatch (draft : t) b =
  let matches (Shape shape) compiled =
    Option.is_some (equal { shape; vocabulary = draft.vocabulary }
                      { shape = compiled; vocabulary = b.vocabulary })
  in
  if draft.vocabulary <> b.vocabulary then Some (Match_vocabulary draft.vocabulary)
  else if not (matches draft.input b.input) then Some (Match_shape "input")
  else if not (matches draft.context b.context) then Some (Match_shape "context")
  else if not (matches draft.proposal b.proposal) then Some (Match_shape "proposal")
  else if not (matches draft.answer b.answer) then Some (Match_shape "answer")
  else if draft.projection <> b.projection then Some (Bind_projection draft.projection)
  else if draft.review <> b.review then Some (Bind_review draft.review)
  else None

let check ~draft ~bindings ~sample =
  let ( let* ) = Result.bind in
  let* _ = Result.map_error (fun e -> Invalid_draft e) (encode draft) in
  match mismatch draft bindings with
  | Some change -> Ok (Blocked { definition = draft; change; simulated = None })
  | None ->
      let simulated = Yojson.Safe.to_string (`Assoc [
        "input", render bindings.input sample.input;
        "context", render bindings.context sample.context;
        "proposal", render bindings.proposal sample.proposal
      ]) in
      if not (String.is_valid_utf_8 simulated) then Error Invalid_sample_utf8
      else if List.mem draft.event bindings.events then
        Ok (Ready { definition = draft; simulated })
      else
        Ok (Blocked { definition = draft; change = Add_event draft.event;
                      simulated = Some simulated })
