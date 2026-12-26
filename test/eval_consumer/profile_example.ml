open Bp3.Taste
open Store

let ok = Result.get_ok
let draft : Descriptor.t = {
  name = "dewey.category"; version = 1; purpose = "classify work";
  event = "registered"; projection = "work"; review = "label";
  input = Shape Text; context = Shape (Optional Text); proposal = Shape Text;
  answer = Shape Text; vocabulary = { version = 1; labels = ["book"; "film"] };
  exclusions = []
}

let with_profile path profile f =
  let t = ok (open_profile ~path ~host:"dewey" ~profile) in
  Fun.protect ~finally:(fun () -> close t) (fun () -> f t)

let load t = ok (definition t ~name:draft.name ~version:1)

let bindings : (string,string option,string,string) Preview.bindings = {
  events = [draft.event]; projection = draft.projection; review = draft.review;
  input = Text; context = Optional Text; proposal = Text; answer = Text;
  vocabulary = draft.vocabulary
}

let source = { event = "commit-1"; family = "work"; source_version = 1; position = Some 1 }
let item = { key = "whole"; input = "same"; context = None }
let only = function [x] -> x | _ -> failwith "expected one example"
let work t = ok (bind t draft bindings)

(* Only the synthetic host knows how to cut a memo. No delivery callback. *)
let memo phase =
  let path = Filename.concat (Sys.getcwd ()) "memo.sqlite" in
  let store = ok (open_profile ~path ~host:"cap" ~profile:"fixture") in
  Fun.protect ~finally:(fun () -> close store) (fun () ->
    let d = {draft with name="cap.topics"; event="committed"; projection="message";
      proposal=Shape (List Text); answer=Shape (List Text);
      vocabulary={version=1; labels=["lifts";"unknown"]}} in
    let compiled = {bindings with events=[d.event]; projection=d.projection;
      proposal=List Text; answer=List Text; vocabulary=d.vocabulary} in
    let src = {source with family="memo-M"} in
    let text = "squatreadwalk" in
    let project spans =
      let child (lo,hi) = {key=Printf.sprintf "%d:%d" lo hi;
        input=String.sub text lo (hi-lo); context=Some src.family} in
      let items = List.map child spans in
      assert (String.concat "" (List.map (fun i -> i.input) items) = text);
      items in
    let initial = project [0,5;5,13] and split = project [0,5;5,9;9,13] in
    if phase = "create" then ok (define store d);
    let b = ok (bind store d compiled) in
    let event = src.event in
    if phase = "create" then (
      ok (activate b ~at:1 ~authorized:true);
      assert (record b src initial = Ok Created);
      let boundary,xs = ok (projection b ~event) in
      let a = List.hd xs and other = List.nth xs 1 in
      let saved = ok (save_expected b a.stamp ~valid_answer:((=) ["lifts"])
        ~preview:(fun _ _ _ _ -> None) (Save (["lifts"],None))) in
      assert (saved.revision = 1);
      assert (replace_expected b ~event ~boundary other.stamp split = Ok 2))
    else (
      let boundary,xs = ok (projection b ~event) in
      assert (boundary = 2 && List.map (fun x -> x.item) xs = split);
      assert (List.for_all (fun x -> x.source = src && x.runs = [] && x.grant = None) xs);
      assert (List.map (fun x -> x.answer) xs = [Some ["lifts"];None;None]);
      assert (List.map (fun x -> x.stamp.revision) xs = [1;0;0]);
      print_endline "restart: memo M at boundary 2: A=lifts, B1 and B2 pending"))

let () =
  memo Sys.argv.(1);
  Experiment_example.run Sys.argv.(1);
  let path p = Filename.concat (Sys.getcwd ()) (p ^ ".sqlite") in
  let at p = with_profile (path p) p in
  match Sys.argv.(1) with
  | "create" ->
      at "A" (fun t ->
        ok (define t draft);
        let b = work t in
        ok (activate b ~at:1 ~authorized:true);
        ok (pause b ~at:2);
        ok (activate b ~at:3 ~authorized:true));
      at "B" (fun t ->
        assert (load t = None);
        ok (define t draft);
        let b = work t in
        ok (activate b ~at:1 ~authorized:true);
        assert (record b source [{item with input="neighbor"}] = Ok Created))
  | "restart" ->
      at "A" (fun t ->
        assert (load t = Some draft);
        let b = work t in
        assert (record b {source with event="paused"; position=Some 2} [item] = Ok Excluded);
        assert (record b source [item] = Ok Created);
        assert (record b source [item] = Ok Identical);
        assert ((only (ok (examples b))).item = item));
      at "B" (fun t ->
        let x = only (ok (examples (work t))) in
        assert (x.source = source && x.item.input = "neighbor"));
      assert (open_profile ~path:(path "A") ~host:"dewey" ~profile:"B" = Error Wrong_profile);
      print_endline "restart: isolated profiles A and B"
  | _ -> failwith "unexpected phase"
