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

let () =
  let path p = Filename.concat (Sys.getcwd ()) (p ^ ".sqlite") in
  let at p = with_profile (path p) p in
  match Sys.argv.(1) with
  | "create" ->
      at "A" (fun t -> ok (define t draft));
      at "B" (fun t -> assert (load t = None))
  | "restart" ->
      at "A" (fun t -> assert (load t = Some draft));
      at "B" (fun t -> assert (load t = None));
      assert (open_profile ~path:(path "A") ~host:"dewey" ~profile:"B" = Error Wrong_profile);
      print_endline "restart: isolated profiles A and B"
  | _ -> failwith "unexpected phase"
