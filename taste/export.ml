type ('p, 'a) candidate = {
  observation : ('p, 'a) Evals.observation;
  grant : Evals.grant option;
}

type sft = { prompt : string; completion : string }
type dpo = { prompt : string; chosen : string; rejected : string }
type encoder_error = No_context | Ambiguous | Unrepresentable
type projection_error = Duplicate_case of Evals.case_id

type counts = {
  pending_review : int;
  not_granted : int;
  stale_grant : int;
  no_context : int;
  ambiguous : int;
  unrepresentable : int;
  identical : int;
}

type 'a batch = { examples : 'a list; skipped : counts }

let zero = {
  pending_review = 0; not_granted = 0; stale_grant = 0; no_context = 0;
  ambiguous = 0; unrepresentable = 0; identical = 0;
}

let case_key { observation; _ } =
  let Evals.Case_id id = observation.run.case_id in
  id

let rec first_duplicate = function
  | a :: (b :: _ as rest) ->
      if String.equal (case_key a) (case_key b) then Some a.observation.run.case_id
      else first_duplicate rest
  | _ -> None

let project format ~identical ~encode candidates =
  let sorted = List.sort (fun a b -> String.compare (case_key a) (case_key b)) candidates in
  let add ({ skipped = s; examples } as batch) { observation; grant } =
    let skip skipped = { batch with skipped } in
    match observation.answer, grant with
    | None, _ -> skip { s with pending_review = s.pending_review + 1 }
    | _, None -> skip { s with not_granted = s.not_granted + 1 }
    | _, Some g when g.format <> format -> skip { s with not_granted = s.not_granted + 1 }
    | _, Some g when g.stamp <> Evals.stamp_of observation ->
        skip { s with stale_grant = s.stale_grant + 1 }
    | Some answer, Some _ ->
        match encode observation.run answer with
        | Error No_context -> skip { s with no_context = s.no_context + 1 }
        | Error Ambiguous -> skip { s with ambiguous = s.ambiguous + 1 }
        | Error Unrepresentable -> skip { s with unrepresentable = s.unrepresentable + 1 }
        | Ok row when identical row -> skip { s with identical = s.identical + 1 }
        | Ok row -> { batch with examples = row :: examples }
  in
  match first_duplicate sorted with
  | Some id -> Error (Duplicate_case id)
  | None ->
      let batch = List.fold_left add { examples = []; skipped = zero } sorted in
      Ok { batch with examples = List.rev batch.examples }

let project_sft ~encode candidates =
  project Evals.Sft ~identical:(fun _ -> false) ~encode candidates

let project_dpo ~encode candidates =
  let identical row = String.equal row.chosen row.rejected in
  project Evals.Dpo ~identical ~encode candidates

type serialization_error = Invalid_text | Too_large

let byte_limit = 64 * 1024 * 1024
let control_escapes = Array.init 32 (Printf.sprintf "\\u%04x")

let jsonl write_row batch =
  let exception Refuse of serialization_error in
  (* Count and fill traverse exactly the same fragments in wire order. *)
  let pass output =
    let pos = ref 0 in
    let emit source start width =
      if width > byte_limit - !pos then raise (Refuse Too_large);
      let offset = !pos in
      pos := offset + width;
      match output with
      | None -> ()
      | Some dst -> Bytes.blit_string source start dst offset width
    in
    let literal s = emit s 0 (String.length s) in
    let quoted s =
      let rec loop i =
        if i < String.length s then
          match s.[i] with
          | '"' -> literal "\\\""; loop (i + 1)
          | '\\' -> literal "\\\\"; loop (i + 1)
          | '\000' .. '\031' as c -> literal control_escapes.(Char.code c); loop (i + 1)
          | _ ->
              let scalar = String.get_utf_8_uchar s i in
              if not (Uchar.utf_decode_is_valid scalar) then raise (Refuse Invalid_text);
              let width = Uchar.utf_decode_length scalar in
              emit s i width;
              loop (i + width)
      in
      literal "\"";
      loop 0;
      literal "\""
    in
    List.iter (write_row literal quoted) batch.examples;
    !pos
  in
  try
    let bytes = Bytes.create (pass None) in
    ignore (pass (Some bytes));
    Ok (Bytes.unsafe_to_string bytes)
  with Refuse error -> Error error

let sft_jsonl batch =
  let write literal quoted { prompt; completion } =
    literal {|{"prompt":|}; quoted prompt;
    literal {|,"completion":|}; quoted completion;
    literal "}\n"
  in
  jsonl write batch

let dpo_jsonl batch =
  let write literal quoted { prompt; chosen; rejected } =
    literal {|{"prompt":|}; quoted prompt;
    literal {|,"chosen":|}; quoted chosen;
    literal {|,"rejected":|}; quoted rejected;
    literal "}\n"
  in
  jsonl write batch
